import XCTest
@testable import MonitorCore

final class MonitorCoreTests: XCTestCase {
    func testDashboardIsOptInAndUsesTheValidatedHost() throws {
        func client(_ extra: String) throws -> MonitorClient {
            let token = String(repeating: "ab", count: 32)
            let json = #"{"host":"mini.example.ts.net","token":"\#(token)"\#(extra)}"#
            return try MonitorClient.configured(data: Data(json.utf8))
        }
        XCTAssertNil(try client("").dashboardURL)
        let enabled = try client(#","dashboard":true"#)
        XCTAssertEqual(enabled.dashboardURL?.absoluteString, "https://mini.example.ts.net/admin")
        XCTAssertThrowsError(try client(#","dashboard":"https://other.example""#))
    }

    private func activity(_ models: String, active: Int = 0, queued: Int = 0) throws -> Snapshot {
        let body = """
        {"active_models":{"models":[\(models)],"model_memory_used":3000000000,
        "total_active_requests":\(active),"total_waiting_requests":\(queued)}}
        """
        return try Snapshot.fromActivity(Data(body.utf8))
    }

    func testIdleReadyAndLoading() throws {
        XCTAssertEqual(try activity("").phase, .idle)
        let ready = try activity(#"{"id":"qwen","ttl_remaining_seconds":31.75}"#)
        XCTAssertEqual(ready.phase, .ready)
        XCTAssertEqual(ready.unloadSeconds, 32)
        XCTAssertEqual(ready.memoryBytes, 3000000000)
        XCTAssertNil(try activity(#"{"id":"pinned","pinned":true,"ttl_remaining_seconds":30}"#).unloadSeconds)
        XCTAssertEqual(try activity(#"{"id":"M","is_loading":true}"#).phase, .loading)
        XCTAssertEqual(try activity(#"{"id":"M"}"#, queued: 2).phase, .queued)
        XCTAssertEqual(try activity(#"{"id":"M"}"#, active: 1).phase, .busy)
    }

    func testAggregateLiveRatesAndFilter() throws {
        let snapshot = try activity("""
        {"id":"A","waiting":[{"request_id":"privateID"}],"generating":[
        {"tokens_per_second":24.5,"prompt":"privateText"},{"tokens_per_second":35.6}]},
        {"id":"B","generating":[{"tokens_per_second":10}],"activities":[{"detail":"privateText"}]}
        """, active: 3, queued: 2)
        XCTAssertEqual(snapshot.phase, .generating)
        XCTAssertEqual(snapshot.generationTPS!, 70.1, accuracy: 0.001)
        XCTAssertEqual(snapshot.menuTitle, "70.1 tok/s")
        XCTAssertEqual(snapshot.active, 3)
        XCTAssertEqual(snapshot.queued, 2)
        XCTAssertNil(snapshot.unloadSeconds)
        let data = try JSONEncoder().encode(snapshot)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("private"))
        XCTAssertEqual(try JSONDecoder().decode(Snapshot.self, from: data), snapshot)
    }

    func testPrefill() throws {
        let snap = try activity(#"{"id":"M","prefilling":[{"processed":500,"total":1000,"speed":820}]}"#, active: 1)
        XCTAssertEqual(snap.phase, .prefilling)
        XCTAssertEqual(snap.menuTitle, "PP 50%")
        XCTAssertEqual(snap.prefillTPS, 820)
        XCTAssertNil(try activity(#"{"id":"M","prefilling":[{"processed":1,"total":0}]}"#).prefillPercent)
        XCTAssertEqual(try activity(#"{"id":"M","prefilling":[{"processed":20,"total":1}]}"#).prefillPercent, 100)
    }

    func testUnavailableAndZeroAreDistinct() throws {
        XCTAssertNil(try activity(#"{"id":"M","generating":[{"tokens_per_second":null}]}"#).generationTPS)
        XCTAssertEqual(try activity(#"{"id":"M","generating":[{"tokens_per_second":0}]}"#).generationTPS, 0)
        XCTAssertThrowsError(try Snapshot.fromActivity(Data("{}".utf8)))
        XCTAssertThrowsError(try Snapshot.fromActivity(Data(#"{"active_models":{"models":null}}"#.utf8)))
    }

    func testReturningToReadyOrIdleKeepsLastRunAvailableWithoutMaskingStatus() throws {
        for phase in ["ready", "idle"] {
            let json = #"{"phase":"\#(phase)","active":0,"queued":0,"lastRun":{"model":"Example-8B","prefillTPS":541.6,"generationTPS":65.14}}"#
            let value = try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
            XCTAssertEqual(value.menuTitle, phase.capitalized)
            XCTAssertEqual(value.lastRun?.summary, "Last run · PP 541.6 tok/s · TG avg ≈65.1 tok/s")
            XCTAssertEqual(value.lastRun?.model, "Example-8B")
        }
    }

    func testNewRunAndWaitingStatesNeverShowOldRatesAsLive() throws {
        let json = #"{"phase":"prefilling","active":1,"queued":0,"prefillTPS":12345,"lastRun":{"model":"Old","generationTPS":98}}"#
        let value = try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
        XCTAssertEqual(value.menuTitle, "PP")
        XCTAssertEqual(try activity("").menuTitle, "Idle")
    }

    func testRestrictHostAndToken() throws {
        let good = "mini.sample-tailnet.ts.net"
        let token = String(repeating: "a", count: 64)
        XCTAssertEqual(try MonitorClient(host: good, token: token).host, good)
        for bad in ["", "a.ts.net", "example.org", "127.0.0.1", "a.b.ts.net:8443", "a.b.ts.net/other", "https://a.b.ts.net", "me@a.b.ts.net", "a.b.ts.net.org", "a..ts.net", "a.-b.ts.net"] {
            XCTAssertThrowsError(try MonitorClient(host: bad, token: token), "\(bad)")
        }
        XCTAssertThrowsError(try MonitorClient(host: good, token: "no"))
    }

    func testRejectNonPrivateFiles() throws {
        XCTAssertThrowsError(try privateContents(of: URL(fileURLWithPath: "/etc/hosts")))
        XCTAssertThrowsError(try privateContents(of: URL(fileURLWithPath: "/dev/null")))
    }
}
