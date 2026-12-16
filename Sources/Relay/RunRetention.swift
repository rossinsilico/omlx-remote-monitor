import CryptoKit
import Darwin
import Foundation
import MonitorCore

struct ActivitySample: Sendable {
    struct TokenCounts: Sendable {
        let prompt: Int64
        let generated: Int64
    }

    let snapshot: Snapshot
    let isSingleRun: Bool
    let identity: SHA256.Digest?
    let generationAverage: Double?
    let tokenCounts: TokenCounts?

    private struct ActivityRows: Decodable {
        struct Pool: Decodable { let models: [Model] }
        struct Model: Decodable { let prefilling: [Row]?; let generating: [Row]? }
        struct Row: Decodable {
            let request_id: String?
            let prompt_tokens: Int64?
            let generated_tokens: Int64?
            let elapsed_seconds: Double?
        }
        let active_models: Pool
    }

    init(data: Data) throws {
        let snapshot = try Snapshot.fromActivity(data)
        self.snapshot = snapshot
        if snapshot.active == 1, snapshot.phase == .prefilling || snapshot.phase == .generating,
           let models = try? JSONDecoder().decode(ActivityRows.self, from: data).active_models.models {
            let rows = models.flatMap { ($0.prefilling ?? []) + ($0.generating ?? []) }
            let row = rows.count == 1 ? rows.first : nil
            isSingleRun = row != nil
            // Cluster's synthetic rank ID is reused across requests.
            if let id = row?.request_id, id != "rank0", (1...512).contains(id.utf8.count) {
                identity = SHA256.hash(data: Data(id.utf8))
            } else {
                identity = nil
            }
            if snapshot.phase == .generating, let tokens = row?.generated_tokens, tokens > 0,
               let elapsed = row?.elapsed_seconds, elapsed.isFinite, elapsed > 0 {
                generationAverage = LastRun(model: nil, prefillTPS: nil, generationTPS: Double(tokens) / elapsed).generationTPS
            } else {
                generationAverage = nil
            }
            if snapshot.phase == .generating, let prompt = row?.prompt_tokens, prompt > 0,
               let generated = row?.generated_tokens, generated > 0 {
                tokenCounts = TokenCounts(prompt: prompt, generated: generated)
            } else {
                tokenCounts = nil
            }
        } else {
            isSingleRun = false
            identity = nil
            generationAverage = nil
            tokenCounts = nil
        }
    }
}

struct RunRetention {
    private struct ActiveRun {
        let identity: SHA256.Digest?
        let model: String?
        var prefillTPS: Double?
        var generationAverage: Double?
        var generationMean = 0.0
        var generationSamples = 0.0
        var tokenCounts: ActivitySample.TokenCounts?

        mutating func record(_ measured: LastRun, sample: ActivitySample) {
            prefillTPS = measured.prefillTPS ?? prefillTPS
            generationAverage = sample.generationAverage ?? generationAverage
            tokenCounts = sample.tokenCounts ?? tokenCounts
            if let generation = measured.generationTPS {
                generationSamples += 1
                generationMean += (generation - generationMean) / generationSamples
            }
        }

        var value: LastRun {
            LastRun(model: model, prefillTPS: prefillTPS, generationTPS: generationAverage ?? generationMean)
        }
    }

    private let file: URL
    private var current: ActiveRun?
    private var stored: LastRun?
    private var active = false
    private var idle = true
    private var quietSince: ContinuousClock.Instant?
    private var history: UsageSample?
    private var historySettling = false
    private var steadyHistory: UsageSample?
    private var pendingMatch: (baseline: UsageSample, counts: ActivitySample.TokenCounts, observed: LastRun)?
    private(set) var latest: LastRun?

    init(file: URL) {
        self.file = file
        if let data = try? privateContents(of: file),
           let run = try? JSONDecoder().decode(LastRun.self, from: data),
           run.prefillTPS != nil || run.generationTPS != nil {
            latest = run
            stored = run
            historySettling = true
        }
    }

    mutating func observe(_ sample: ActivitySample, at now: ContinuousClock.Instant = .now) -> Snapshot {
        let status = sample.snapshot
        let hasActivity = status.active > 0 || status.phase == .prefilling || status.phase == .generating
        idle = !hasActivity && (status.phase == .idle || status.phase == .ready)
        if hasActivity {
            history = nil
            historySettling = true
            pendingMatch = nil
            if sample.identity == nil || (active && current?.identity != sample.identity) {
                steadyHistory = nil
            }
        } else if active {
            quietSince = now
        }
        if !idle && !hasActivity {
            // A single waiting request has not advanced the completion counters.
            if status.phase != .queued || status.queued != 1 { steadyHistory = nil }
            pendingMatch = nil
        }
        active = hasActivity

        if sample.isSingleRun {
            let measured = LastRun(model: status.model, prefillTPS: status.prefillTPS, generationTPS: status.generationTPS)
            let matches = sample.identity != nil && current?.identity == sample.identity && current?.model == measured.model
            if !matches {
                if current != nil { steadyHistory = nil }
                if let previous = current,
                   previous.model != measured.model || (previous.identity != nil && sample.identity != nil) {
                    retain(previous.value)
                    persistLatest()
                    current = nil
                }
                if sample.identity != nil || current == nil || measured.prefillTPS != nil ||
                    measured.generationTPS != nil || sample.generationAverage != nil {
                    current = ActiveRun(identity: sample.identity, model: measured.model)
                }
            }
            if let before = current?.tokenCounts, let counts = sample.tokenCounts,
               before.prompt != counts.prompt || before.generated > counts.generated {
                steadyHistory = nil
            }
            current?.record(measured, sample: sample)
        } else if !hasActivity {
            if let current {
                let observed = current.value
                retain(observed)
                if idle, let baseline = steadyHistory, let counts = current.tokenCounts, observed.model != nil {
                    pendingMatch = (baseline, counts, observed)
                }
                steadyHistory = nil
            }
            current = nil
            persistLatest()
        }
        return addingLatest(to: status)
    }

    mutating func observeHistory(_ sample: UsageSample?, at now: ContinuousClock.Instant = .now) {
        guard let sample else {
            history = nil
            historySettling = true
            steadyHistory = nil
            pendingMatch = nil
            return
        }
        guard !active, quietSince.map({ $0.duration(to: now) >= .seconds(sample.flushSeconds) }) ?? true else { return }
        let previous = history
        history = sample
        if idle || sample != steadyHistory {
            steadyHistory = idle && sample == previous ? sample : nil
        }
        if let pendingMatch {
            self.pendingMatch = nil
            let observed = pendingMatch.observed
            if let completion = sample.singleRun(since: pendingMatch.baseline),
               completion.run.model == observed.model, completion.promptTokens == pendingMatch.counts.prompt,
               completion.generatedTokens >= pendingMatch.counts.generated, let generation = completion.run.generationTPS {
                retain(LastRun(model: observed.model, prefillTPS: completion.run.prefillTPS ?? observed.prefillTPS,
                               generationTPS: generation, isEstimated: false))
                persistLatest()
            }
        }
        guard let previous else { return }
        guard sample.follows(previous) else {
            historySettling = true
            return
        }
        // Allow two successful baselines after live activity to absorb delayed flushes.
        if historySettling {
            historySettling = false
            return
        }
        if let completion = sample.singleRun(since: previous) {
            retain(completion.run)
            persistLatest()
        }
    }

    func addingLatest(to status: Snapshot) -> Snapshot {
        Snapshot(phase: status.phase, model: status.model, generationTPS: status.generationTPS,
                 prefillTPS: status.prefillTPS, prefillPercent: status.prefillPercent, active: status.active,
                 queued: status.queued, memoryBytes: status.memoryBytes, unloadSeconds: status.unloadSeconds,
                 lastRun: latest)
    }

    private mutating func retain(_ run: LastRun) {
        if run.prefillTPS != nil || run.generationTPS != nil { latest = run }
    }

    private mutating func persistLatest() {
        guard let latest, latest != stored, let data = try? JSONEncoder().encode(latest) else { return }
        var temporary = Array(file.deletingLastPathComponent().appendingPathComponent(".last-run.XXXXXX").path.utf8CString)
        let fd = temporary.withUnsafeMutableBufferPointer { mkstemp($0.baseAddress!) }
        guard fd >= 0 else { return }
        let path = String(cString: temporary)
        defer { _ = unlink(path) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try handle.close()
            if rename(path, file.path) == 0 { stored = latest }
        } catch {
            try? handle.close()
        }
    }
}
