import Foundation
import Darwin

public enum MonitorError: Error {
    case configuration, unauthorized, unavailable, invalidResponse
}

/// Open before checking attributes so a replaced file cannot change the result.
public func privateContents(of url: URL) throws -> Data {
    let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { throw MonitorError.configuration }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? handle.close() }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_uid == geteuid(),
          info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o077 == 0,
          info.st_size > 0, info.st_size <= 65536,
          let data = try handle.read(upToCount: 65537), data.count == info.st_size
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
    private struct Config: Decodable { let host: String; let token: String; let dashboard: Bool? }
    private static let session = pinnedSession()
    public let host: String
    public let dashboardURL: URL?
    private let token: String

    public static func configured() throws -> MonitorClient {
        let file = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/omlx-remote-monitor/client.json")
        return try configured(data: privateContents(of: file))
    }

    public static func configured(data: Data) throws -> MonitorClient {
        guard let config = try? JSONDecoder().decode(Config.self, from: data)
        else { throw MonitorError.configuration }
        return try MonitorClient(host: config.host, token: config.token, dashboard: config.dashboard == true)
    }

    public init(host: String, token: String, dashboard: Bool = false) throws {
        let host = host.lowercased()
        let labels = host.components(separatedBy: ".")
        guard labels.count == 4, host.hasSuffix(".ts.net"),
              labels.allSatisfy({ label in
                  (1...63).contains(label.utf8.count) && !label.hasPrefix("-") && !label.hasSuffix("-") &&
                  label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
              }),
              token.utf8.count == 64,
              token.utf8.allSatisfy({ (97...102).contains($0) || (48...57).contains($0) })
        else { throw MonitorError.configuration }
        self.host = host
        dashboardURL = dashboard ? URL(string: "https://\(host)/admin") : nil
        self.token = token
    }

    public func fetch() async throws -> Snapshot {
        guard let url = URL(string: "https://\(host):8443/v1/status") else { throw MonitorError.configuration }
        var request = URLRequest(url: url)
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
