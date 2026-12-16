import Foundation
import MonitorCore
import XCTest
@testable import Relay

final class LastRunTests: XCTestCase {
    func testSingleRunKeepsPositivePrefillThroughGenerationAndRelaunch() throws {
        let file = try temporaryFile()
        var retention = RunRetention(file: file)
        _ = retention.observe(try prefill(id: "first", speed: 440))
        _ = retention.observe(try prefill(id: "first", speed: 0))
        _ = retention.observe(try generation(id: "first", speed: 34))
        let idle = retention.observe(try sample(#"[]"#))
        XCTAssertEqual(idle.phase, .idle)
        XCTAssertNil(idle.prefillTPS)
        XCTAssertNil(idle.generationTPS)
        XCTAssertEqual(idle.lastRun, LastRun(model: "model", prefillTPS: 440, generationTPS: 34))

        let data = try Data(contentsOf: file)
        let written = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(written.keys), ["model", "prefillTPS", "generationTPS", "isEstimated"])
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
        var afterRelaunch = RunRetention(file: file)
        XCTAssertEqual(afterRelaunch.observe(try sample(#"[]"#)).lastRun, idle.lastRun)
    }

    func testNewSameModelRunNeverInheritsPreviousRates() throws {
        var retention = RunRetention(file: try temporaryFile())
        _ = retention.observe(try prefill(id: "first", speed: 321))
        _ = retention.observe(try generation(id: "first", speed: 31))
        let placeholder = retention.observe(try generation(id: "next", speed: 0))
        let previous = LastRun(model: "model", prefillTPS: 321, generationTPS: 31)
        XCTAssertEqual(placeholder.lastRun, previous)
        let next = retention.observe(try generation(id: "next", speed: 12))
        XCTAssertEqual(next.lastRun, previous)
        let idle = retention.observe(try sample("[]"))
        XCTAssertEqual(idle.lastRun, LastRun(model: "model", prefillTPS: nil, generationTPS: 12))
    }

    func testConcurrentRatesAndLoadingLeaveLatestRunIntact() throws {
        var retention = RunRetention(file: try temporaryFile())
        _ = retention.observe(try generation(id: "first", speed: 18))
        _ = retention.observe(try sample("[]"))
        let multiple = retention.observe(try sample(#"[{"id":"other","generating":[{"request_id":"two","tokens_per_second":26},{"request_id":"three","tokens_per_second":28}]}]"#, active: 2))
        XCTAssertEqual(multiple.generationTPS, 54)
        let loading = retention.observe(try sample(#"[{"id":"different","is_loading":true}]"#))
        XCTAssertEqual(loading.lastRun, LastRun(model: "model", prefillTPS: nil, generationTPS: 18))
    }

    func testRetainedGenerationRateUsesCumulativeTokensWhileLiveKeepsInstantaneousRate() throws {
        var retention = RunRetention(file: try temporaryFile())
        _ = retention.observe(try generation(id: "first", speed: 60, tokens: 90, elapsed: 3))
        let live = retention.observe(try generation(id: "first", speed: 100, tokens: 120, elapsed: 5))
        XCTAssertEqual(live.generationTPS, 100)
        XCTAssertNil(live.lastRun)
        XCTAssertEqual(retention.observe(try sample("[]")).lastRun,
                       LastRun(model: "model", prefillTPS: nil, generationTPS: 24))
    }

    func testRetainedGenerationRateUsesMeanWhenCumulativeTimingIsUnavailable() throws {
        var retention = RunRetention(file: try temporaryFile())
        _ = retention.observe(try generation(id: "first", speed: 12))
        _ = retention.observe(try generation(id: "first", speed: 30, tokens: 46, elapsed: 0))
        _ = retention.observe(try generation(id: "first", speed: 0))
        XCTAssertEqual(retention.observe(try sample("[]")).lastRun,
                       LastRun(model: "model", prefillTPS: nil, generationTPS: 21))
    }

    func testOlderSnapshotsDecodeAndRetainedValuesAreSanitizedOnDecode() throws {
        let older = #"{"phase":"ready","active":0,"queued":0}"#
        XCTAssertNil(try JSONDecoder().decode(Snapshot.self, from: Data(older.utf8)).lastRun)
        let untrusted = #"{"model":"/private/weights/model","prefillTPS":-50,"generationTPS":34}"#
        let run = try JSONDecoder().decode(LastRun.self, from: Data(untrusted.utf8))
        XCTAssertEqual(run.model, "model")
        XCTAssertNil(run.prefillTPS)
        XCTAssertEqual(run.generationTPS, 34)
        XCTAssertTrue(run.isEstimated)
        XCTAssertNil(LastRun(model: "a\nline", prefillTPS: .infinity, generationTPS: 0).model)
        XCTAssertNil(LastRun(model: nil, prefillTPS: .infinity, generationTPS: 0).prefillTPS)
        XCTAssertNil(LastRun(model: nil, prefillTPS: .infinity, generationTPS: 0).generationTPS)
    }

    func testHistoryUsesOneRequestDeltaInsteadOfTheDailyAverage() throws {
        var retention = RunRetention(file: try temporaryFile())
        let now = ContinuousClock.now
        retention.observeHistory(try usage(requests: 2, prompt: 200, cached: 40, completion: 60,
                                           prefill: 1, generation: 10), at: now)
        XCTAssertNil(retention.latest)
        retention.observeHistory(try usage(requests: 3, prompt: 300, cached: 60, completion: 180,
                                           prefill: 3, generation: 14), at: now + .seconds(5))
        XCTAssertEqual(retention.latest, LastRun(model: "historical-model", prefillTPS: 40, generationTPS: 30, isEstimated: false))
    }

    func testHistorySkipsMultipleRequestsResetsAndDayRollover() throws {
        var retention = RunRetention(file: try temporaryFile())
        let now = ContinuousClock.now
        retention.observeHistory(try usage(requests: 2), at: now)
        retention.observeHistory(try usage(requests: 4), at: now + .seconds(5))
        retention.observeHistory(try usage(requests: 2), at: now + .seconds(10))
        // The different day has exactly one extra request, but the counters are unrelated.
        retention.observeHistory(try usage(requests: 3, day: 17), at: now + .seconds(15))
        XCTAssertNil(retention.latest)
        retention.observeHistory(try usage(requests: 4, day: 17, enabled: false), at: now + .seconds(20))
        XCTAssertNil(retention.latest)
    }

    func testHistoryRebaselinesDelayedCompletionsAfterLiveActivity() throws {
        var retention = RunRetention(file: try temporaryFile())
        let now = ContinuousClock.now
        retention.observeHistory(try usage(requests: 10), at: now)
        _ = retention.observe(try generation(id: "live", speed: 18), at: now + .seconds(1))
        _ = retention.observe(try sample("[]"), at: now + .seconds(2))
        retention.observeHistory(try usage(requests: 11), at: now + .seconds(5))
        retention.observeHistory(try usage(requests: 12), at: now + .seconds(10))
        retention.observeHistory(try usage(requests: 13), at: now + .seconds(15))
        XCTAssertEqual(retention.latest, LastRun(model: "model", prefillTPS: nil, generationTPS: 18))
        retention.observeHistory(try usage(requests: 14), at: now + .seconds(20))
        XCTAssertEqual(retention.latest, LastRun(model: "historical-model", prefillTPS: 50, generationTPS: 20, isEstimated: false))
    }

    func testCompletedHistoryUpgradesMatchingEstimateAfterFlushWindow() throws {
        var retention = RunRetention(file: try temporaryFile())
        let now = ContinuousClock.now
        try observeSteadyHistory(&retention, startingAt: now)
        _ = retention.observe(try prefill(id: "live", speed: 400), at: now + .seconds(6))
        _ = retention.observe(try generation(id: "live", speed: 84, tokens: 120, elapsed: 4), at: now + .seconds(7))
        _ = retention.observe(try sample("[]"), at: now + .seconds(8))
        let completion = try usage(requests: 3, prompt: 1200, completion: 400, prefill: 4, generation: 15, model: "model")
        retention.observeHistory(completion, at: now + .seconds(12))
        XCTAssertEqual(retention.latest, LastRun(model: "model", prefillTPS: 400, generationTPS: 30))
        retention.observeHistory(completion, at: now + .seconds(13))
        XCTAssertEqual(retention.latest, LastRun(model: "model", prefillTPS: 400, generationTPS: 40, isEstimated: false))
    }

    func testCompletedHistoryWithDifferentPromptOrTooFewGeneratedTokensKeepsEstimate() throws {
        for (prompt, completion) in [(1199, 400), (1200, 319)] {
            var retention = RunRetention(file: try temporaryFile())
            let now = ContinuousClock.now
            try observeSteadyHistory(&retention, startingAt: now)
            _ = retention.observe(try generation(id: "live", speed: 84, tokens: 120, elapsed: 4), at: now + .seconds(7))
            _ = retention.observe(try sample("[]"), at: now + .seconds(8))
            let unmatched = try usage(requests: 3, prompt: prompt, completion: completion, model: "model")
            retention.observeHistory(unmatched, at: now + .seconds(13))
            XCTAssertEqual(retention.latest, LastRun(model: "model", prefillTPS: nil, generationTPS: 30))
        }
    }

    func testQueueBeforeOneRequestDoesNotDiscardTheIdleBaseline() throws {
        var retention = RunRetention(file: try temporaryFile())
        let now = ContinuousClock.now
        try observeSteadyHistory(&retention, startingAt: now)
        let queued = try ActivitySample(data: Data(#"{"active_models":{"models":[{"id":"model","waiting_requests":1}],"total_active_requests":0,"total_waiting_requests":1}}"#.utf8))
        _ = retention.observe(queued, at: now + .seconds(6))
        retention.observeHistory(try usage(requests: 2, model: "model"), at: now + .seconds(10))
        _ = retention.observe(try prefill(id: "next", speed: 411), at: now + .seconds(11))
        _ = retention.observe(try generation(id: "next", speed: 91, tokens: 100, elapsed: 2), at: now + .seconds(12))
        _ = retention.observe(try sample("[]"), at: now + .seconds(13))
        let result = try usage(requests: 3, prompt: 1200, completion: 400, prefill: 6, generation: 15, model: "model")
        retention.observeHistory(result, at: now + .seconds(19))
        XCTAssertEqual(retention.latest, LastRun(model: "model", prefillTPS: 500, generationTPS: 40, isEstimated: false))
    }

    func testHistoryFromSupersededRunCannotReplaceTheNewerRun() throws {
        var retention = RunRetention(file: try temporaryFile())
        let now = ContinuousClock.now
        try observeSteadyHistory(&retention, startingAt: now)
        _ = retention.observe(try generation(id: "first", speed: 84, tokens: 120, elapsed: 4), at: now + .seconds(7))
        _ = retention.observe(try sample("[]"), at: now + .seconds(8))
        _ = retention.observe(try generation(id: "next", speed: 60, tokens: 90, elapsed: 2), at: now + .seconds(9))
        _ = retention.observe(try sample("[]"), at: now + .seconds(10))
        let delayed = try usage(requests: 3, prompt: 1200, completion: 400, prefill: 6, generation: 15, model: "model")
        retention.observeHistory(delayed, at: now + .seconds(15))
        XCTAssertEqual(retention.latest, LastRun(model: "model", prefillTPS: nil, generationTPS: 45))
    }

    func testHistoryRequestKeepsSameLoopbackOriginAndRequestsAggregatesOnly() throws {
        let settings = #"{"server":{"port":9010},"auth":{"api_key":"test.key~1"}}"#
        let request = try ActivityRequest(settings: Data(settings.utf8)).usageRequest
        XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:9010/admin/api/usage?range=today")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test.key~1")
    }

    private func prefill(id: String, speed: Int) throws -> ActivitySample {
        try sample(#"[{"id":"/weights/model","prefilling":[{"request_id":"\#(id)","speed":\#(speed),"processed":500,"total":1000,"detail":"ignore"}]}]"#, active: 1)
    }

    private func generation(id: String, speed: Int, tokens: Int = 0, elapsed: Int = 0) throws -> ActivitySample {
        try sample(#"[{"id":"/weights/model","generating":[{"request_id":"\#(id)","tokens_per_second":\#(speed),"generated_tokens":\#(tokens),"elapsed_seconds":\#(elapsed),"prompt_tokens":1000,"detail":"ignore"}]}]"#, active: 1)
    }

    private func sample(_ models: String, active: Int = 0) throws -> ActivitySample {
        let body = #"{"active_models":{"models":\#(models),"total_active_requests":\#(active),"total_waiting_requests":0}}"#
        return try ActivitySample(data: Data(body.utf8))
    }

    private func observeSteadyHistory(_ retention: inout RunRetention, startingAt now: ContinuousClock.Instant) throws {
        let baseline = try usage(requests: 2, model: "model")
        _ = retention.observe(try sample("[]"), at: now)
        retention.observeHistory(baseline, at: now)
        retention.observeHistory(baseline, at: now + .seconds(5))
    }

    private func usage(requests: Int, prompt: Int? = nil, cached: Int? = nil, completion: Int? = nil,
                       prefill: Int? = nil, generation: Int? = nil, day: Int = 16, enabled: Bool = true,
                       model: String = "historical-model") throws -> UsageSample? {
        let counters = """
        "requests":\(requests), "prompt_tokens":\(prompt ?? requests * 100), "cached_tokens":\(cached ?? 0),
        "completion_tokens":\(completion ?? requests * 100), "prefill_seconds":\(prefill ?? requests * 2),
        "generation_seconds":\(generation ?? requests * 5), "generation_tps":200, "prefill_tps":200
        """
        let body = """
        {"range":"today","start":"2026-12-\(day)T00:00:00-05:00","end":"2026-12-\(day + 1)T00:00:00-05:00",
         "enabled":\(enabled),"available":true,"flush_seconds":5,"dropped_requests":0,
         "totals":{\(counters)},"models":[{"model_id":"/private/\(model)",\(counters)}]}
        """
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-\(day)T15:00:00-05:00"))
        return try UsageSample(data: Data(body.utf8), at: date)
    }

    private func temporaryFile() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory.appendingPathComponent("last-run.json")
    }
}
