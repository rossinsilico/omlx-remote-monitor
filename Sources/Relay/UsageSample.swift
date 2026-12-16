import Foundation
import MonitorCore

struct UsageSample: Equatable, Sendable {
    struct Completion {
        let run: LastRun
        let promptTokens: Int64
        let generatedTokens: Int64
    }

    private struct Counts: Decodable, Equatable, Sendable {
        let requests: Int64
        let prompt_tokens: Int64
        let cached_tokens: Int64
        let completion_tokens: Int64
        let prefill_seconds: Double
        let generation_seconds: Double

        static let zero = Counts(requests: 0, prompt_tokens: 0, cached_tokens: 0, completion_tokens: 0,
                                 prefill_seconds: 0, generation_seconds: 0)

        var isValid: Bool {
            requests >= 0 && cached_tokens >= 0 && prompt_tokens >= cached_tokens && completion_tokens >= 0 &&
                prefill_seconds.isFinite && prefill_seconds >= 0 && generation_seconds.isFinite && generation_seconds >= 0
        }

        func subtracting(_ base: Counts) -> Counts? {
            let delta = Counts(requests: requests - base.requests, prompt_tokens: prompt_tokens - base.prompt_tokens,
                               cached_tokens: cached_tokens - base.cached_tokens,
                               completion_tokens: completion_tokens - base.completion_tokens,
                               prefill_seconds: prefill_seconds - base.prefill_seconds,
                               generation_seconds: generation_seconds - base.generation_seconds)
            return delta.isValid ? delta : nil
        }
    }

    private struct Payload: Decodable {
        struct Model: Decodable {
            private enum CodingKeys: String, CodingKey { case model_id }
            let name: String?
            let counts: Counts

            init(from decoder: Decoder) throws {
                let row = try decoder.container(keyedBy: CodingKeys.self)
                let id = try row.decode(String.self, forKey: .model_id)
                name = LastRun(model: id, prefillTPS: nil, generationTPS: nil).model
                counts = try Counts(from: decoder)
            }
        }

        let range: String
        let start: String
        let end: String
        let enabled: Bool
        let available: Bool
        let flush_seconds: Int
        let dropped_requests: Int64
        let totals: Counts
        let models: [Model]
    }

    let flushSeconds: Int
    private let bounds: Range<Date>
    private let dropped: Int64
    private let totals: Counts
    private let models: [String: Counts]

    init?(data: Data, at now: Date = .now) throws {
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        let formatter = ISO8601DateFormatter()
        guard payload.enabled, payload.available, payload.range == "today",
              let start = formatter.date(from: payload.start), let end = formatter.date(from: payload.end),
              start <= now, now < end, (82_800...90_000).contains(end.timeIntervalSince(start)),
              (1...60).contains(payload.flush_seconds), payload.dropped_requests >= 0, payload.totals.isValid
        else { return nil }
        var models: [String: Counts] = [:]
        for model in payload.models {
            guard let name = model.name, models[name] == nil, model.counts.isValid else { return nil }
            models[name] = model.counts
        }
        flushSeconds = payload.flush_seconds
        bounds = start..<end
        dropped = payload.dropped_requests
        totals = payload.totals
        self.models = models
    }

    func follows(_ base: UsageSample) -> Bool {
        bounds == base.bounds && dropped == base.dropped && flushSeconds == base.flushSeconds &&
            totals.subtracting(base.totals) != nil && base.models.keys.allSatisfy { models[$0] != nil }
    }

    func singleRun(since base: UsageSample) -> Completion? {
        guard follows(base), let total = totals.subtracting(base.totals), total.requests == 1 else { return nil }
        var result: Completion?
        for (name, counts) in models {
            guard let delta = counts.subtracting(base.models[name] ?? .zero) else { return nil }
            if delta == .zero { continue }
            guard result == nil, delta.requests == 1, delta.prompt_tokens == total.prompt_tokens,
                  delta.cached_tokens == total.cached_tokens, delta.completion_tokens == total.completion_tokens
            else { return nil }

            let prefill = delta.prefill_seconds > 0 ? Double(delta.prompt_tokens - delta.cached_tokens) / delta.prefill_seconds : nil
            let generation = delta.generation_seconds > 0 ? Double(delta.completion_tokens) / delta.generation_seconds : nil
            result = Completion(run: LastRun(model: name, prefillTPS: prefill, generationTPS: generation, isEstimated: false),
                                promptTokens: delta.prompt_tokens, generatedTokens: delta.completion_tokens)
        }
        return result
    }
}
