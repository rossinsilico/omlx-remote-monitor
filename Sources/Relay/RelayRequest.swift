import Foundation

enum HTTPStatus: String, Error {
    case ok = "200 OK"
    case badRequest = "400 Bad Request"
    case unauthorized = "401 Unauthorized"
    case notFound = "404 Not Found"
    case methodNotAllowed = "405 Method Not Allowed"
    case headersTooLarge = "431 Request Header Fields Too Large"
    case badGateway = "502 Bad Gateway"
    case unavailable = "503 Service Unavailable"

    func response(body: Data = Data()) -> Data {
        var headers = "HTTP/1.1 \(rawValue)\r\nConnection: close\r\nCache-Control: no-store\r\nContent-Length: \(body.count)\r\n"
        switch self {
        case .ok: headers += "Content-Type: application/json\r\n"
        case .unauthorized: headers += "WWW-Authenticate: Bearer\r\n"
        case .methodNotAllowed: headers += "Allow: GET\r\n"
        default: break
        }
        var message = Data((headers + "\r\n").utf8)
        message.append(body)
        return message
    }
}

struct RelayRequest {
    static let maxHeaderBytes = 8_192
    static let endOfHeaders = Data("\r\n\r\n".utf8)
    private static let headerNameBytes = Set("!#$%&'*+-.^_`|~0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ".utf8)
    private let authorization: String?

    init(data: Data) throws {
        guard data.count <= Self.maxHeaderBytes else { throw HTTPStatus.headersTooLarge }
        guard let end = data.range(of: Self.endOfHeaders), end.upperBound == data.endIndex,
              let head = String(data: data[..<end.lowerBound], encoding: .ascii) else {
            throw HTTPStatus.badRequest
        }

        let lines = head.components(separatedBy: "\r\n")
        let requestLine = lines[0]
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: false)
        guard requestLine.utf8.allSatisfy({ (32...126).contains($0) }), parts.count == 3,
              !parts[0].isEmpty, !parts[1].isEmpty, parts[2] == "HTTP/1.1" else { throw HTTPStatus.badRequest }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            let field = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard field.count == 2, !field[0].isEmpty, field[0].utf8.allSatisfy(Self.headerNameBytes.contains),
                  field[1].utf8.allSatisfy({ $0 == 9 || (32...126).contains($0) }) else {
                throw HTTPStatus.badRequest
            }
            let name = field[0].lowercased()
            guard headers[name] == nil else { throw HTTPStatus.badRequest }
            headers[name] = field[1].trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        }
        guard let host = headers["host"], !host.isEmpty, !host.contains(where: { $0.isWhitespace || $0 == "," }),
              headers["transfer-encoding"] == nil,
              headers["content-length", default: "0"] == "0" else { throw HTTPStatus.badRequest }
        guard parts[0] == "GET" else { throw HTTPStatus.methodNotAllowed }
        guard parts[1] == "/v1/status" else { throw HTTPStatus.notFound }
        authorization = headers["authorization"]
    }

    func isAuthorized(with token: RelayToken) -> Bool {
        guard let fields = authorization?.split(separator: " "), fields.count == 2,
              fields[0].lowercased() == "bearer" else { return false }
        return token.matches(fields[1].utf8)
    }
}

struct RelayToken {
    private let bytes: Data

    init(fileContents: Data) throws {
        var token = fileContents
        if token.last == 10 {
            token.removeLast()
            if token.last == 13 { token.removeLast() }
        }
        guard token.count == 64, token.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw HTTPStatus.unavailable
        }
        bytes = token
    }

    func matches(_ candidate: Substring.UTF8View) -> Bool {
        guard candidate.count == bytes.count else { return false }
        return zip(bytes, candidate).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}
