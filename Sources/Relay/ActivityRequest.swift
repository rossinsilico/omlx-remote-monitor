import Foundation
import MonitorCore

struct ActivityRequest: Sendable {
    private struct Settings: Decodable {
        struct Server: Decodable { let port: UInt16 }
        struct Auth: Decodable { let api_key: String }

        let server: Server
        let auth: Auth
    }

    let request: URLRequest

    init(settings: Data) throws {
        let settings = try JSONDecoder().decode(Settings.self, from: settings)
        let port = settings.server.port
        let key = settings.auth.api_key
        guard port != 0, port != Relay.port, !key.isEmpty, key.utf8.allSatisfy({ (33...126).contains($0) }),
              let url = URL(string: "http://127.0.0.1:\(port)/admin/api/activity") else {
            throw HTTPStatus.unavailable
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        self.request = request
    }

    var usageRequest: URLRequest {
        var usage = request
        usage.url = URL(string: "/admin/api/usage?range=today", relativeTo: request.url)?.absoluteURL
        usage.timeoutInterval = 1.5
        return usage
    }

    func activity(using session: URLSession) async throws -> ActivitySample {
        try await ActivitySample(data: Self.load(request, using: session))
    }

    func usage(using session: URLSession) async -> UsageSample? {
        guard let data = try? await Self.load(usageRequest, using: session) else { return nil }
        return try? UsageSample(data: data)
    }

    private static func load(_ request: URLRequest, using session: URLSession) async throws -> Data {
        let maxBytes = 1_048_576
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == request.url,
              http.expectedContentLength <= maxBytes else { throw HTTPStatus.badGateway }

        var data = Data()
        for try await byte in bytes {
            guard data.count < maxBytes else { throw HTTPStatus.badGateway }
            data.append(byte)
        }
        return data
    }
}
