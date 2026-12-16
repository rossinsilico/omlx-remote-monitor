import Foundation

/// This is the complete public wire format. Never forward the raw activity body.
public struct Snapshot: Codable, Sendable, Equatable {
    public enum Phase: String, Codable, Sendable {
        case idle, ready, loading, queued, prefilling, generating, busy
    }

    public let phase: Phase
    public let model: String?
    public let generationTPS: Double?
    public let prefillTPS: Double?
    public let prefillPercent: Int?
    public let active: Int
    public let queued: Int
    public let memoryBytes: Int64?
    public let unloadSeconds: Int?
    public let lastRun: LastRun?

    public init(phase: Phase, model: String?, generationTPS: Double?, prefillTPS: Double?,
                prefillPercent: Int?, active: Int, queued: Int, memoryBytes: Int64?, unloadSeconds: Int?,
                lastRun: LastRun? = nil) {
        self.phase = phase
        self.model = model
        self.generationTPS = generationTPS
        self.prefillTPS = prefillTPS
        self.prefillPercent = prefillPercent
        self.active = active
        self.queued = queued
        self.memoryBytes = memoryBytes
        self.unloadSeconds = unloadSeconds
        self.lastRun = lastRun
    }

    public var phaseLabel: String {
        switch phase {
        case .prefilling: return "Reading prompt"
        case .generating: return "Generating"
        case .loading: return "Loading model"
        default: return phase.rawValue.capitalized
        }
    }

    public var showingRates: Bool { phase == .generating || phase == .prefilling }

    public var menuTitle: String {
        switch phase {
        case .prefilling: return prefillPercent.map { "PP \($0)%" } ?? "PP"
        case .generating: return generationTPS.map { String(format: "%.1f tok/s", $0) } ?? "GEN"
        case .queued: return "Wait \(queued)"
        case .loading: return "Loading…"
        default: return phaseLabel
        }
    }

    public var pollInterval: TimeInterval {
        switch phase {
        case .idle: return 5
        default: return 1
        }
    }

    var isValid: Bool {
        (0...100).contains(prefillPercent ?? 0) && (0...Int(Int32.max)).contains(unloadSeconds ?? 0)
            && (0...1_000_000).contains(active) && (0...1_000_000).contains(queued)
            && (memoryBytes ?? 0) >= 0 && (model?.utf8.count ?? 0) <= 512
            && [generationTPS, prefillTPS].compactMap { $0 }.allSatisfy { (0...1e12).contains($0) }
    }
}

// Match only the fields used by the display. In particular, ignore request IDs,
// filesystem paths, user text and per-request activity descriptions.
private struct Activity: Decodable {
    let active_models: Pool
    struct Pool: Decodable {
        let models: [Model]
        let model_memory_used: Int64?
        let total_active_requests: Int
        let total_waiting_requests: Int
    }
    struct Model: Decodable {
        let id: String
        let is_loading: Bool?
        let pinned: Bool?
        let ttl_remaining_seconds: Double?
        let generating: [Generation]?
        let prefilling: [Prefill]?
        let active_requests: Int?
        let waiting_requests: Int?
    }
    struct Generation: Decodable { let tokens_per_second: Double? }
    struct Prefill: Decodable { let speed: Double?; let processed: Double?; let total: Double? }
}

extension Snapshot {
    public static func fromActivity(_ data: Data) throws -> Snapshot {
        let pool = try JSONDecoder().decode(Activity.self, from: data).active_models
        let models = pool.models
        let active = pool.total_active_requests
        let queued = pool.total_waiting_requests
        let decoding = models.flatMap { $0.generating ?? [] }
        let reading = models.flatMap { $0.prefilling ?? [] }
        let phase: Phase
        let focus: Activity.Model?
        if !decoding.isEmpty {
            phase = .generating
            focus = models.first { $0.generating?.isEmpty == false }
        } else if !reading.isEmpty {
            phase = .prefilling
            focus = models.first { $0.prefilling?.isEmpty == false }
        } else if let loading = models.first(where: { $0.is_loading == true }) {
            phase = .loading
            focus = loading
        } else if active > 0 {
            phase = .busy
            focus = models.first { ($0.active_requests ?? 0) > 0 }
        } else if queued > 0 {
            phase = .queued
            focus = models.first { ($0.waiting_requests ?? 0) > 0 }
        } else {
            phase = models.isEmpty ? .idle : .ready
            focus = models.first
        }

        func combined(_ values: [Double?]) -> Double? {
            let rates = values.compactMap { $0 }.filter { $0 >= 0 }
            return rates.isEmpty ? nil : rates.reduce(0, +)
        }
        var progress: Int?
        let total = reading.compactMap(\.total).reduce(0, +)
        if total > 0 && total.isFinite && reading.allSatisfy({ ($0.total ?? 0) > 0 && ($0.processed ?? -1) >= 0 }) {
            let done = reading.compactMap(\.processed).reduce(0, +)
            progress = Int((min(1, done / total) * 100).rounded())
        }
        var remaining: Int?
        if phase == .ready, focus?.pinned != true, let ttl = focus?.ttl_remaining_seconds,
           (0...Double(Int32.max)).contains(ttl) {
            remaining = Int(ttl.rounded(.up))
        }
        let name = focus?.id.split(separator: "/").last.map(String.init)
        let result = Snapshot(phase: phase, model: name, generationTPS: combined(decoding.map(\.tokens_per_second)),
                              prefillTPS: combined(reading.map(\.speed)), prefillPercent: progress, active: active,
                              queued: queued, memoryBytes: pool.model_memory_used, unloadSeconds: remaining)
        guard result.isValid else { throw MonitorError.invalidResponse }
        return result
    }
}
