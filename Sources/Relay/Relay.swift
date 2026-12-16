import Foundation
import MonitorCore
import Network

@main
enum RelayMain {
    static func main() {
        do {
            let relay = try Relay()
            relay.start()
            withExtendedLifetime(relay) { dispatchMain() }
        } catch {
            listenerFailed()
        }
    }

    static func listenerFailed() -> Never {
        FileHandle.standardError.write(Data("Relay could not listen on 127.0.0.1:18082.\n".utf8))
        exit(1)
    }
}

final class Relay {
    static let port: UInt16 = 18082
    private let listener: NWListener
    private let queue = DispatchQueue(label: "omlx-monitor-relay")
    private let session = pinnedSession()
    private let home = FileManager.default.homeDirectoryForCurrentUser
    private var clients: [ObjectIdentifier: RelayClient] = [:]

    init() throws {
        let port = NWEndpoint.Port(integerLiteral: Self.port)
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
        parameters.requiredInterfaceType = .loopback
        // requiredLocalEndpoint already supplies the port.
        listener = try NWListener(using: parameters)
    }

    func start() {
        listener.stateUpdateHandler = { state in
            if case .failed = state { RelayMain.listenerFailed() }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self, clients.count < 8,
                  case let .hostPort(.ipv4(address), _) = connection.endpoint,
                  address.rawValue == IPv4Address.loopback.rawValue else {
                connection.cancel()
                return
            }
            let id = ObjectIdentifier(connection)
            let client = RelayClient(connection: connection, queue: queue, home: home, session: session) { [weak self] in
                self?.clients.removeValue(forKey: id)
            }
            clients[id] = client
            client.start()
        }
        listener.start(queue: queue)
    }
}

// The listener queue owns all mutable connection state.
private final class RelayClient: @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let home: URL
    private let session: URLSession
    private let timer: DispatchSourceTimer
    private let onClose: () -> Void
    private var input = Data()
    private var closed = false
    private var work: Task<Void, Never>?

    init(connection: NWConnection, queue: DispatchQueue, home: URL, session: URLSession, onClose: @escaping () -> Void) {
        self.connection = connection
        self.queue = queue
        self.home = home
        self.session = session
        self.onClose = onClose
        timer = DispatchSource.makeTimerSource(queue: queue)
    }

    func start() {
        timer.schedule(deadline: .now() + .seconds(5))
        timer.setEventHandler { [weak self] in self?.close() }
        timer.activate()
        connection.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.close() }
        }
        connection.start(queue: queue)
        receive()
    }

    private func receive() {
        let remaining = RelayRequest.maxHeaderBytes + 1 - input.count
        connection.receive(minimumIncompleteLength: 1, maximumLength: remaining) { [weak self] data, _, complete, error in
            guard let self, !closed else { return }
            guard error == nil else {
                close()
                return
            }
            if let data { input.append(data) }
            if input.range(of: RelayRequest.endOfHeaders) != nil {
                handleRequest()
            } else if input.count >= RelayRequest.maxHeaderBytes {
                send(HTTPStatus.headersTooLarge.response())
            } else if complete {
                send(HTTPStatus.badRequest.response())
            } else {
                receive()
            }
        }
    }

    private func handleRequest() {
        do {
            let request = try RelayRequest(data: input)
            input = Data()
            work = Task { [weak self, queue, home, session] in
                let reply = await Self.status(for: request, home: home, session: session)
                queue.async { [weak self] in self?.send(reply) }
            }
        } catch let status as HTTPStatus {
            send(status.response())
        } catch {
            send(HTTPStatus.badRequest.response())
        }
    }

    private static func status(for request: RelayRequest, home: URL, session: URLSession) async -> Data {
        let upstream: ActivityRequest
        do {
            let tokenURL = home.appendingPathComponent(".config/omlx-remote-monitor/relay.token")
            let token = try RelayToken(fileContents: privateContents(of: tokenURL))
            guard request.isAuthorized(with: token) else { return HTTPStatus.unauthorized.response() }
            let settingsURL = home.appendingPathComponent(".omlx/settings.json")
            upstream = try ActivityRequest(settings: privateContents(of: settingsURL))
        } catch {
            return HTTPStatus.unavailable.response()
        }
        do {
            let body = try await upstream.filteredStatus(using: session)
            return HTTPStatus.ok.response(body: body)
        } catch {
            return HTTPStatus.badGateway.response()
        }
    }

    private func send(_ data: Data) {
        guard !closed else { return }
        connection.send(content: data, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] _ in
            self?.close()
        })
    }

    private func close() {
        guard !closed else { return }
        closed = true
        timer.cancel()
        work?.cancel()
        connection.cancel()
        onClose()
    }
}
