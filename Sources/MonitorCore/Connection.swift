import Foundation
import Darwin

public enum MonitorError: Error {
    case configuration, unauthorized, unavailable, invalidResponse
}

/// Open before checking attributes so a replaced file cannot change the result.
public func privateContents(of url: URL) throws -> Data {
    guard let data = try privateContentsIfPresent(of: url) else { throw MonitorError.configuration }
    return data
}

private func privateContentsIfPresent(of url: URL) throws -> Data? {
    let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
    if fd < 0, errno == ENOENT { return nil }
    guard fd >= 0 else { throw MonitorError.configuration }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? handle.close() }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_uid == geteuid(),
          info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o077 == 0,
          info.st_size > 0, info.st_size <= 65536,
          let data = try? handle.read(upToCount: 65537), data.count == info.st_size
    else { throw MonitorError.configuration }
    return data
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Keep credentials on the configured origin. HTTPS uses normal system trust.
public func pinnedSession() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.connectionProxyDictionary = [:]
    config.timeoutIntervalForRequest = 4
    config.timeoutIntervalForResource = 6
    return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
}

public struct MonitorClient: Sendable {
    private struct Config: Codable {
        var host: String?
        var token: String?
        var dashboard: Bool?
        var local: Bool?
    }

    private static let session = pinnedSession()
    private static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/omlx-remote-monitor", isDirectory: true)

    public let host: String
    public let dashboardURL: URL?
    public let isLocal: Bool
    let statusURL: URL
    private let token: String

    public static func configured() throws -> MonitorClient {
        try configured(in: directory)
    }

    static func configured(in directory: URL) throws -> MonitorClient {
        let file = directory.appendingPathComponent("client.json")
        if let data = try privateContentsIfPresent(of: file) {
            return try configured(data: data, in: directory)
        }
        return try local(in: directory)
    }

    public static func configured(data: Data) throws -> MonitorClient {
        try configured(data: data, in: directory)
    }

    private static func configured(data: Data, in directory: URL) throws -> MonitorClient {
        guard let config = try? JSONDecoder().decode(Config.self, from: data)
        else { throw MonitorError.configuration }
        if config.local == true {
            guard config.host == nil, config.token == nil, config.dashboard == nil
            else { throw MonitorError.configuration }
            return try local(in: directory)
        }
        guard let host = config.host, let token = config.token else { throw MonitorError.configuration }
        return try MonitorClient(host: host, token: token, dashboard: config.dashboard == true)
    }

    public static func local() throws -> MonitorClient {
        try local(in: directory)
    }

    static func local(in directory: URL) throws -> MonitorClient {
        try MonitorClient(localToken: relayToken(in: directory))
    }

    private init(localToken: String) {
        host = "This Mac"
        isLocal = true
        dashboardURL = nil
        statusURL = URL(string: "http://127.0.0.1:18082/v1/status")!
        token = localToken
    }

    public static func pairingCode(host: String) throws -> String {
        try pairingCode(host: host, in: directory)
    }

    static func pairingCode(host: String, in directory: URL) throws -> String {
        let client = try MonitorClient(host: host, token: relayToken(in: directory))
        return "omlx1:\(client.host):\(client.token)"
    }

    public static func paired(code: String, preservingDashboard: URL? = nil) throws -> MonitorClient {
        let fields = code.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: ":")
        guard fields.count == 3, fields[0] == "omlx1" else { throw MonitorError.configuration }
        return try MonitorClient(host: fields[1], token: fields[2],
                                 dashboard: preservingDashboard?.host == fields[1].lowercased())
    }

    private static func relayToken(in directory: URL) throws -> String {
        var data = try privateContents(of: directory.appendingPathComponent("relay.token"))
        if data.last == 10 {
            data.removeLast()
            if data.last == 13 { data.removeLast() }
        }
        guard let token = String(data: data, encoding: .utf8), validToken(token)
        else { throw MonitorError.configuration }
        return token
    }

    private static func validToken(_ token: String) -> Bool {
        token.utf8.count == 64 && token.utf8.allSatisfy { (97...102).contains($0) || (48...57).contains($0) }
    }

    public init(host: String, token: String, dashboard: Bool = false) throws {
        let host = host.lowercased()
        let labels = host.components(separatedBy: ".")
        guard labels.count == 4, host.hasSuffix(".ts.net"),
              labels.allSatisfy({ label in
                  (1...63).contains(label.utf8.count) && !label.hasPrefix("-") && !label.hasSuffix("-") &&
                  label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
              }),
              Self.validToken(token), let statusURL = URL(string: "https://\(host):8443/v1/status")
        else { throw MonitorError.configuration }
        self.host = host
        isLocal = false
        dashboardURL = dashboard ? URL(string: "https://\(host)/admin") : nil
        self.statusURL = statusURL
        self.token = token
    }

    public func save() throws {
        try save(in: Self.directory)
    }

    func save(in directory: URL) throws {
        let config = isLocal ? Config(local: true) : Config(host: host, token: token, dashboard: dashboardURL != nil)
        guard let data = try? JSONEncoder().encode(config) else { throw MonitorError.configuration }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            throw MonitorError.configuration
        }
        let dir = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard dir >= 0 else { throw MonitorError.configuration }
        defer { close(dir) }
        var info = stat()
        guard fstat(dir, &info) == 0, info.st_uid == geteuid(), fchmod(dir, 0o700) == 0
        else { throw MonitorError.configuration }

        let name = ".client.\(UUID().uuidString)"
        let fd = openat(dir, name, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw MonitorError.configuration }
        defer { unlinkat(dir, name, 0) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard fchmod(fd, 0o600) == 0 else { throw MonitorError.configuration }
        do {
            try file.write(contentsOf: data)
            try file.close()
        } catch {
            throw MonitorError.configuration
        }
        guard renameat(dir, name, dir, "client.json") == 0 else { throw MonitorError.configuration }
    }

    public func fetch() async throws -> Snapshot {
        do {
            return try await fetchSnapshot()
        } catch let error as MonitorError {
            throw error
        } catch {
            try Task.checkCancellation()
            throw MonitorError.unavailable
        }
    }

    private func fetchSnapshot() async throws -> Snapshot {
        var request = URLRequest(url: statusURL)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (bytes, response) = try await Self.session.bytes(for: request)
        defer { bytes.task.cancel() }
        switch (response as? HTTPURLResponse)?.statusCode {
        case 401, 403: throw MonitorError.unauthorized
        case 200: break
        case 502, 503, 504: throw MonitorError.unavailable
        default: throw MonitorError.invalidResponse
        }
        var body = Data()
        for try await byte in bytes {
            guard body.count < 8192 else { throw MonitorError.invalidResponse }
            body.append(byte)
        }
        guard let snapshot = try? JSONDecoder().decode(Snapshot.self, from: body), snapshot.isValid
        else { throw MonitorError.invalidResponse }
        return snapshot
    }
}
