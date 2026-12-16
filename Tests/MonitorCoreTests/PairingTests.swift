import XCTest
@testable import MonitorCore

final class PairingTests: XCTestCase {
    private let host = "mini.example.ts.net"
    private let token = String(repeating: "ab", count: 32)

    func testRejectsConflictingLocalAndRemoteConfiguration() {
        let data = Data(#"{"local":true,"host":"mini.example.ts.net","token":"\#(token)"}"#.utf8)
        XCTAssertThrowsError(try MonitorClient.configured(data: data))
    }

    func testDiscoversLocalWhenThereIsNoClientConfig() throws {
        try withDirectory { directory in
            try write("\(token)\r\n", named: "relay.token", in: directory)
            let client = try MonitorClient.configured(in: directory)
            XCTAssertTrue(client.isLocal)
            XCTAssertEqual(client.host, "This Mac")
            XCTAssertNil(client.dashboardURL)
            XCTAssertEqual(client.statusURL.absoluteString, "http://127.0.0.1:18082/v1/status")
        }
    }

    func testPrefersExistingRemoteConfiguration() throws {
        try withDirectory { directory in
            try write(token, named: "relay.token", in: directory)
            try write(#"{"host":"mini.example.ts.net","token":"\#(token)","dashboard":true}"#,
                      named: "client.json", in: directory)
            let client = try MonitorClient.configured(in: directory)
            XCTAssertFalse(client.isLocal)
            XCTAssertEqual(client.statusURL.absoluteString, "https://mini.example.ts.net:8443/v1/status")
            XCTAssertEqual(client.dashboardURL?.absoluteString, "https://mini.example.ts.net/admin")
        }
    }

    func testNeverDiscardsInvalidExistingClientConfig() throws {
        try withDirectory { directory in
            try write(token, named: "relay.token", in: directory)
            try write("{}", named: "client.json", in: directory)
            XCTAssertThrowsError(try MonitorClient.configured(in: directory))
        }
    }

    func testNeverDiscardsAnExistingClientConfigSymlink() throws {
        try withDirectory { directory in
            try write(token, named: "relay.token", in: directory)
            try FileManager.default.createSymbolicLink(atPath: directory.appendingPathComponent("client.json").path,
                                                       withDestinationPath: "missing")
            XCTAssertThrowsError(try MonitorClient.configured(in: directory))
        }
    }

    func testLocalAndPairingRequireAPrivateRelayToken() throws {
        try withDirectory { directory in
            XCTAssertThrowsError(try MonitorClient.configured(in: directory))
            try write(token, named: "relay.token", in: directory, mode: 0o644)
            XCTAssertThrowsError(try MonitorClient.local(in: directory))
            XCTAssertThrowsError(try MonitorClient.pairingCode(host: host, in: directory))
        }
    }

    func testPairingCodeRoundTripsThroughTheClipboardFormat() throws {
        try withDirectory { directory in
            try write("\(token)\n", named: "relay.token", in: directory)
            let code = try MonitorClient.pairingCode(host: "MINI.Example.TS.NET", in: directory)
            XCTAssertEqual(code, "omlx1:mini.example.ts.net:\(token)")
            let client = try MonitorClient.paired(code: "\n\(code)\n")
            XCTAssertEqual(client.host, host)
            XCTAssertNil(client.dashboardURL)
            let dashboard = URL(string: "https://mini.example.ts.net/admin")
            XCTAssertEqual(try MonitorClient.paired(code: code, preservingDashboard: dashboard).dashboardURL?.absoluteString,
                           "https://mini.example.ts.net/admin")
            let other = "omlx1:other.example.ts.net:\(token)"
            XCTAssertNil(try MonitorClient.paired(code: other, preservingDashboard: dashboard).dashboardURL)
        }
    }

    func testRejectsMalformedPairingCodes() {
        for code in ["omlx2:\(host):\(token)", "omlx1:127.0.0.1:\(token)", "omlx1:\(host):8443:\(token)",
                     "omlx1:\(host)/v1/status:\(token)", "omlx1: \(host):\(token)",
                     "omlx1:\(host):\(token.dropLast())", "omlx1:\(host):\(token.uppercased())"] {
            XCTAssertThrowsError(try MonitorClient.paired(code: code)) { error in
                XCTAssertFalse(String(reflecting: error).contains(self.token))
            }
        }
    }

    func testSaveCreatesPrivateRemoteConfigAndReplacesItAtomically() throws {
        try withDirectory { directory in
            let config = directory.appendingPathComponent("client.json")
            let oldConfig = directory.appendingPathComponent("previous.json")
            let client = try MonitorClient(host: host, token: token, dashboard: true)
            try client.save(in: directory)
            XCTAssertEqual(try mode(of: directory), 0o700)
            XCTAssertEqual(try mode(of: config), 0o600)
            XCTAssertEqual(try MonitorClient.configured(in: directory).dashboardURL?.absoluteString,
                           "https://mini.example.ts.net/admin")

            try FileManager.default.linkItem(at: config, to: oldConfig)
            let replacement = try MonitorClient.paired(code: "omlx1:other.example.ts.net:\(token)")
            try replacement.save(in: directory)
            XCTAssertEqual(try MonitorClient.configured(in: directory).host, "other.example.ts.net")
            XCTAssertEqual(try MonitorClient.configured(data: privateContents(of: oldConfig)).host, host)
        }
    }

    func testSaveLocalStoresOnlyTheMode() throws {
        try withDirectory { directory in
            try write(token, named: "relay.token", in: directory)
            try MonitorClient.local(in: directory).save(in: directory)
            let contents = try privateContents(of: directory.appendingPathComponent("client.json"))
            XCTAssertEqual(try JSONSerialization.jsonObject(with: contents) as? [String: Bool], ["local": true])
            XCTAssertTrue(try MonitorClient.configured(in: directory).isLocal)
        }
    }

    private func withDirectory(_ body: (URL) throws -> Void) throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: root) }
        try body(root.appendingPathComponent("config", isDirectory: true))
    }

    private func write(_ contents: String, named name: String, in directory: URL, mode: Int = 0o600) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent(name)
        try Data(contents.utf8).write(to: file)
        try manager.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path)
    }

    private func mode(of url: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    }
}
