import AppKit
import MonitorCore
import SwiftUI

struct MonitorPopover: View {
    @ObservedObject var monitor: Monitor
    @State private var configuring = false

    private var needsSetup: Bool {
        if case .setup = monitor.status { return true }
        return false
    }

    var body: some View {
        if configuring || needsSetup {
            ConnectionView(isLocal: monitor.isLocal, canGoBack: !needsSetup) {
                configuring = false
                monitor.reconnect()
            } close: { configuring = false }
        } else {
            PopoverContents(
                status: monitor.status, host: monitor.host, dashboardURL: monitor.dashboardURL,
                isPaused: monitor.isPaused, refresh: monitor.refresh, togglePause: monitor.togglePause,
                quit: { NSApp.terminate(nil) }, configure: { configuring = true }
            )
        }
    }
}

struct PopoverContents: View {
    let status: MonitorStatus
    let host: String?
    let dashboardURL: URL?
    let isPaused: Bool
    let refresh: () -> Void
    let togglePause: () -> Void
    let quit: () -> Void
    var configure: () -> Void = {}
    @State var showingLast = false
    private var history: LastRun? { showingLast ? status.snapshot?.lastRun : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Divider()

            if let history {
                modelRow(history.model)
                rates(generation: history.generationTPS, prefill: history.prefillTPS,
                      generationLabel: history.isEstimated ? "Generation · est. avg" : "Generation · avg")
            } else if let snapshot = status.snapshot {
                metrics(snapshot)
            } else if let detail = status.detail {
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let host {
                Label(host, systemImage: host == "This Mac" ? "desktopcomputer" : "network")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityLabel("Server \(host)")
                    .help(host)
            }

            Divider()
            controls
        }
        .padding(16)
        .frame(width: 320)
        .fixedSize(horizontal: false, vertical: true)
        .onDisappear { showingLast = false }
        .onChange(of: status.snapshot?.showingRates == true) { _, live in
            if live { showingLast = false }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(nsImage: Brand.icon)
                .resizable()
                .frame(width: 46, height: 46)
                .padding(.leading, -4)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text("oMLX Remote Monitor").font(.headline)
                HStack(spacing: 4) {
                    Image(systemName: history == nil ? status.symbol : "clock.arrow.circlepath")
                        .foregroundStyle(history == nil ? status.tint : Color.secondary)
                    Text(history == nil ? status.title : "Last run").foregroundStyle(.secondary)
                }
                .font(.subheadline)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if status.snapshot?.lastRun != nil {
                Button {
                    showingLast.toggle()
                } label: {
                    HStack(spacing: 3) {
                        if history == nil { Image(systemName: "chevron.left") }
                        Text(history == nil ? "Last run" : "Now")
                        if history != nil { Image(systemName: "chevron.right") }
                    }
                    .font(.caption.weight(.medium))
                    .fixedSize()
                }
                .buttonStyle(MonitorButtonStyle())
                .accessibilityLabel(history == nil ? "View last run" : "Return to current status")
            }
        }
    }

    private func modelRow(_ name: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("Model").foregroundStyle(.secondary).fixedSize()
            Spacer(minLength: 0)
            Text(name ?? "—").multilineTextAlignment(.trailing)
                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                .help(name ?? "No loaded model")
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }

    private func rates(generation: Double?, prefill: Double?, generationLabel: String = "Generation") -> some View {
        HStack(spacing: 10) {
            rate(generationLabel, generation)
            rate("Prefill", prefill)
        }
    }

    private func metrics(_ snapshot: Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            modelRow(snapshot.model)

            if snapshot.showingRates {
                rates(generation: snapshot.generationTPS, prefill: snapshot.prefillTPS)
            }

            if let percent = snapshot.prefillPercent {
                VStack(spacing: 5) {
                    detailRow("Prefill progress", "\(percent)%")
                    GeometryReader { bounds in
                        Capsule().fill(.quaternary)
                        Capsule().fill(Color.accentColor)
                            .frame(width: bounds.size.width * CGFloat(percent) / 100)
                    }
                    .frame(height: 5)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Prefill progress")
                .accessibilityValue("\(percent)%")
            }

            detailRow("Requests", "\(snapshot.active) active, \(snapshot.queued) queued")

            if let bytes = snapshot.memoryBytes {
                detailRow("Server memory", ByteCountFormatter.string(fromByteCount: bytes, countStyle: .memory))
            }
            if let seconds = snapshot.unloadSeconds {
                detailRow("Unloads in", Duration.seconds(seconds).formatted(.units(
                    allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2
                )))
            }
        }
    }

    private func detailRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary).fixedSize()
            Spacer(minLength: 8)
            Text(value)
                .monospacedDigit()
                .lineLimit(1)
                .truncationMode(.middle)
                .help(value)
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }

    private func rate(_ label: String, _ value: Double?) -> some View {
        let number = value.map { $0.formatted(.number.precision(.fractionLength(1))) }
        return VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(number ?? "—")
                    .font(.system(.title2, design: .rounded, weight: .semibold))
                    .monospacedDigit()
                if number != nil {
                    Text("tok/s")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(number.map { "\($0) tokens per second" } ?? "Unavailable")
    }

    private var controls: some View {
        HStack(spacing: 6) {
            Button(action: refresh) {
                Label("Refresh", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
            }
            .keyboardShortcut("r")
            .help("Refresh now")
            .disabled(isPaused)

            Button(action: togglePause) {
                Label(isPaused ? "Resume" : "Pause", systemImage: isPaused ? "play.fill" : "pause.fill")
            }

            Spacer(minLength: 4)

            Button(action: configure) {
                Label("Connection", systemImage: "gearshape").labelStyle(.iconOnly)
            }
            .help("Connection and pairing")

            if let dashboardURL {
                Button {
                    NSWorkspace.shared.open(dashboardURL)
                } label: {
                    Label("Open dashboard", systemImage: "arrow.up.right.square").labelStyle(.iconOnly)
                }
                .help("Open the oMLX dashboard")
            }

            Button("Quit", action: quit).keyboardShortcut("q")
        }
        .buttonStyle(MonitorButtonStyle())
    }
}

struct MonitorButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline)
            .padding(.horizontal, 9)
            .frame(minWidth: 30, minHeight: 26)
            .background(.primary.opacity(configuration.isPressed ? 0.18 : 0.08),
                        in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.5)
    }
}
