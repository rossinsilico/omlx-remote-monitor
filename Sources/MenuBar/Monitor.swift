import Foundation
import MonitorCore
import SwiftUI

enum MonitorStatus {
    case connecting, paused, sleeping, setup, unauthorized, unavailable, invalidResponse
    case live(Snapshot)

    var title: String {
        switch self {
        case .connecting: "Connecting"
        case .paused: "Paused"
        case .sleeping: "Sleeping"
        case .setup: "Setup required"
        case .unauthorized: "Access denied"
        case .unavailable: "Server unreachable"
        case .invalidResponse: "Unexpected response"
        case .live(let snapshot): snapshot.phaseLabel
        }
    }

    var symbol: String {
        switch self {
        case .connecting: "arrow.clockwise"
        case .paused: "pause.circle"
        case .sleeping: "moon.circle"
        case .setup, .unauthorized, .unavailable, .invalidResponse: "exclamationmark.circle"
        case .live(let snapshot):
            switch snapshot.phase {
            case .idle: "moon.circle"
            case .ready: "checkmark.circle"
            case .loading: "arrow.down.circle"
            case .queued: "clock"
            case .prefilling: "chart.bar"
            case .generating, .busy: "waveform"
            }
        }
    }

    var tint: Color {
        switch self {
        case .setup, .unauthorized, .unavailable, .invalidResponse: .orange
        case .connecting, .paused, .sleeping: .secondary
        case .live(let snapshot): snapshot.phase == .idle ? .secondary : .accentColor
        }
    }

    var snapshot: Snapshot? {
        if case .live(let snapshot) = self { return snapshot }
        return nil
    }

    var menuTitle: String {
        if let snapshot { return snapshot.menuTitle }
        switch self {
        case .setup: return "Set up"
        case .paused: return "Paused"
        case .unauthorized, .unavailable, .invalidResponse: return "Offline"
        default: return ""
        }
    }

    var detail: String? {
        switch self {
        case .connecting: "Checking the oMLX server…"
        case .paused: "Resume to see live model activity."
        case .sleeping: nil
        case .setup: "Choose which Mac to monitor."
        case .unauthorized: "Open Connection to pair again."
        case .unavailable: "Check that the server and Tailscale are running."
        case .invalidResponse: "The monitor couldn’t read the server’s status."
        case .live: nil
        }
    }
}

@MainActor
final class Monitor: ObservableObject {
    @Published private(set) var status: MonitorStatus = .connecting
    @Published private(set) var host: String?
    @Published private(set) var isPaused = false

    private var isSleeping = false
    private var client: MonitorClient?
    private var request: Task<Void, Never>?
    private var timer: Timer?
    private var retryDelay: TimeInterval = 5

    var dashboardURL: URL? { client?.dashboardURL }
    var isLocal: Bool { client?.isLocal == true }

    func reconnect() {
        if isPaused { isPaused = false }
        status = .connecting
        refresh()
    }

    func refresh() {
        guard !isPaused, !isSleeping else { return }
        client = nil
        retryDelay = 5
        if status.snapshot == nil { status = .connecting }
        if let request {
            request.cancel()
        } else {
            poll()
        }
    }

    func togglePause() {
        isPaused.toggle()
        updateSuspension()
    }

    func setSleeping(_ sleeping: Bool) {
        isSleeping = sleeping
        updateSuspension()
    }

    private func updateSuspension() {
        if isPaused || isSleeping {
            timer?.invalidate()
            timer = nil
            request?.cancel()
            status = isPaused ? .paused : .sleeping
        } else {
            refresh()
        }
    }

    private func poll() {
        timer?.invalidate()
        timer = nil
        guard request == nil, !isPaused, !isSleeping else { return }

        let client: MonitorClient
        do {
            client = try self.client ?? MonitorClient.configured()
            self.client = client
            host = client.host
        } catch {
            host = nil
            status = .setup
            return
        }

        request = Task { [weak self] in
            let result: Result<Snapshot, Error>
            do {
                result = .success(try await client.fetch())
            } catch {
                result = .failure(error)
            }
            self?.finish(result, cancelled: Task.isCancelled)
        }
    }

    private func finish(_ result: Result<Snapshot, Error>, cancelled: Bool) {
        request = nil
        guard !isPaused, !isSleeping else { return }
        if cancelled {
            poll()
            return
        }

        switch result {
        case .success(let snapshot):
            status = .live(snapshot)
            retryDelay = 5
            schedule(after: snapshot.pollInterval)
        case .failure(let error):
            switch error as? MonitorError {
            case .configuration:
                client = nil
                host = nil
                status = .setup
                return
            case .unauthorized: status = .unauthorized
            case .invalidResponse: status = .invalidResponse
            case .unavailable, nil: status = .unavailable
            }
            schedule(after: retryDelay)
            retryDelay = min(retryDelay * 2, 60)
        }
    }

    private func schedule(after seconds: TimeInterval) {
        let timer = Timer(timeInterval: seconds, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
        timer.tolerance = seconds / 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
}
