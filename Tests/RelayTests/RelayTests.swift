import Foundation
import XCTest
@testable import Relay

final class RelayTests: XCTestCase {
    private let relayKey = String(repeating: "a1", count: 32)

    func testLoopbackListenerCanBeCreated() {
        XCTAssertNoThrow(try Relay())
    }

    func testRelayRequiresExactBearerToken() throws {
        let token = try RelayToken(fileContents: Data((relayKey + "\n").utf8))
        XCTAssertTrue(try request("aUtHoRiZaTiOn: bEaReR \(relayKey)").isAuthorized(with: token))
        XCTAssertFalse(try request("Authorization: Bearer \(String(repeating: "a2", count: 32))").isAuthorized(with: token))
        XCTAssertFalse(try request("Authorization: Bearer \(relayKey.uppercased())").isAuthorized(with: token))
        XCTAssertFalse(try request("Authorization: Basic \(relayKey)").isAuthorized(with: token))
        XCTAssertFalse(try request().isAuthorized(with: token))
    }

    func testRejectsMalformedTokenFiles() {
        for value in ["", relayKey.uppercased(), " \(relayKey)", "\(relayKey)\n\n", "\(relayKey)0"] {
            XCTAssertThrowsError(try RelayToken(fileContents: Data(value.utf8)))
        }
    }

    func testRejectsAmbiguousHeadersAndRequestBodies() {
        for header in [
            "Host: localhost",
            "Authorization: Bearer \(relayKey)\r\nauthorization: Bearer \(relayKey)",
            "Authorization:\r\n Bearer \(relayKey)",
            "Authorization : Bearer \(relayKey)",
            "Authorization: Bearer \(relayKey)\u{0}",
            "Transfer-Encoding: chunked",
            "Content-Length: 0\r\nContent-Length: 0",
            "Content-Length: 0, 0",
            "Content-Length: 5",
        ] {
            XCTAssertThrowsError(try request(header)) { error in
                XCTAssertEqual(error as? HTTPStatus, .badRequest)
            }
        }
        let pipelined = "GET /v1/status HTTP/1.1\r\nHost: localhost\r\n\r\nGET /other HTTP/1.1\r\n\r\n"
        XCTAssertThrowsError(try RelayRequest(data: Data(pipelined.utf8)))
    }

    func testRequiresBoundedHTTP11StatusRequest() {
        XCTAssertThrowsError(try request(line: "POST /v1/status HTTP/1.1")) { error in
            XCTAssertEqual(error as? HTTPStatus, .methodNotAllowed)
        }
        for path in ["/admin/api/activity", "/v1/status?x=1", "http://localhost/v1/status"] {
            XCTAssertThrowsError(try request(line: "GET \(path) HTTP/1.1")) { error in
                XCTAssertEqual(error as? HTTPStatus, .notFound)
            }
        }
        XCTAssertThrowsError(try request(line: "GET /v1/status HTTP/1.0"))
        XCTAssertThrowsError(try RelayRequest(data: Data("GET /v1/status HTTP/1.1\r\n\r\n".utf8)))
        XCTAssertThrowsError(try request("X-Long: \(String(repeating: "x", count: 8_192))")) { error in
            XCTAssertEqual(error as? HTTPStatus, .headersTooLarge)
        }
    }

    func testActivityRequestUsesOnlyFixedLoopbackEndpointAndMainKey() throws {
        let settings = #"{"server":{"port":9010,"host":"example.invalid"},"auth":{"api_key":"test.key~1","secret_key":"other"}}"#
        let upstream = try ActivityRequest(settings: Data(settings.utf8)).request
        XCTAssertEqual(upstream.url?.absoluteString, "http://127.0.0.1:9010/admin/api/activity")
        XCTAssertEqual(upstream.httpMethod, "GET")
        XCTAssertEqual(upstream.value(forHTTPHeaderField: "Authorization"), "Bearer test.key~1")
    }

    func testRejectsInvalidPortAndUnsafeUpstreamKey() {
        for settings in [
            #"{"server":{"port":0},"auth":{"api_key":"test"}}"#,
            #"{"server":{"port":65536},"auth":{"api_key":"test"}}"#,
            #"{"server":{"port":18082},"auth":{"api_key":"test"}}"#,
            #"{"server":{"port":9010},"auth":{"api_key":""}}"#,
            #"{"server":{"port":9010},"auth":{"api_key":null}}"#,
            #"{"server":{"port":9010},"auth":{"api_key":"test\r\nX-Forged: header"}}"#,
        ] {
            XCTAssertThrowsError(try ActivityRequest(settings: Data(settings.utf8)))
        }
    }

    private func request(_ header: String? = nil, line: String = "GET /v1/status HTTP/1.1") throws -> RelayRequest {
        let extra = header.map { "\($0)\r\n" } ?? ""
        return try RelayRequest(data: Data("\(line)\r\nHost: localhost\r\n\(extra)\r\n".utf8))
    }
}
