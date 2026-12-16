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
    private let home = FileManager.default.homeDirectoryForCurrentUser
    private let sampler: RelaySampler
    private var clients: [ObjectIdentifier: RelayClient] = [:]

    init() throws {
        let port = NWEndpoint.Port(integerLiteral: Self.port)
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
        parameters.requiredInterfaceType = .loopback
        // requiredLocalEndpoint already supplies the port.
        listener = try NWListener(using: parameters)
        sampler = RelaySampler(file: home.appendingPathComponent(".config/omlx-remote-monitor/last-run.json"))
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
            let client = RelayClient(connection: connection, queue: queue, home: home, sampler: sampler) { [weak self] in
                self?.clients.removeValue(forKey: id)
            }
            clients[id] = client
            client.start()
        }
        listener.start(queue: queue)
    }
}

private actor RelaySampler {
    private let file: URL
    private let session = pinnedSession()
    private lazy var retention = RunRetention(file: file)
    private var inFlight: Task<Snapshot, Error>?
    private var lastUsagePoll: ContinuousClock.Instant?

    init(file: URL) { self.file = file }

    func status(for upstream: ActivityRequest) async throws -> Snapshot {
        if let inFlight { return try await inFlight.value }
        let task = Task { try await refresh(upstream) }
        inFlight = task
        defer { inFlight = nil }
        return try await task.value
    }

    private func refresh(_ upstream: ActivityRequest) async throws -> Snapshot {
        let now = ContinuousClock.now
        let pollHistory = lastUsagePoll.map { $0.duration(to: now) >= .seconds(5) } ?? true
        if pollHistory { lastUsagePoll = now }
        async let history = pollHistory ? upstream.usage(using: session) : nil
        do {
            let activity = try await upstream.activity(using: session)
            let status = retention.observe(activity)
            guard pollHistory else { return status }
            retention.observeHistory(await history, at: now)
            return retention.addingLatest(to: status)
        } catch {
            retention.observeHistory(nil)
            throw error
        }
    }
}

// The listener queue owns all mutable connection state.
private final class RelayClient: @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let home: URL
    private let sampler: RelaySampler
    private let timer: DispatchSourceTimer
    private let onClose: () -> Void
    private var input = Data()
    private var closed = false
    private var work: Task<Void, Never>?

    init(connection: NWConnection, queue: DispatchQueue, home: URL, sampler: RelaySampler, onClose: @escaping () -> Void) {
        self.connection = connection
        self.queue = queue
        self.home = home
        self.sampler = sampler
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
            work = Task { [weak self, queue, home, sampler] in
                let reply = await Self.status(for: request, home: home, sampler: sampler)
                queue.async { [weak self] in self?.send(reply) }
            }
        } catch let status as HTTPStatus {
            send(status.response())
        } catch {
            send(HTTPStatus.badRequest.response())
        }
    }

    private static func status(for request: RelayRequest, home: URL, sampler: RelaySampler) async -> Data {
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
            let status = try await sampler.status(for: upstream)
            let body = try JSONEncoder().encode(status)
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
