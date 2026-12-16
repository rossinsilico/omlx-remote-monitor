import AppKit
import MonitorCore
import SwiftUI

struct MonitorPopover: View {
    @ObservedObject var monitor: Monitor

    var body: some View {
        PopoverContents(
            status: monitor.status,
            host: monitor.host,
            dashboardURL: monitor.dashboardURL,
            isPaused: monitor.isPaused,
            refresh: monitor.refresh,
            togglePause: monitor.togglePause,
            quit: { NSApp.terminate(nil) }
        )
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

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Divider()

            if let snapshot = status.snapshot {
                metrics(snapshot)
            } else if let detail = status.detail {
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let host {
                Label(host, systemImage: "network")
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
        .frame(width: 304)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: status.symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(status.tint)
                .frame(width: 36, height: 36)
                .background(status.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text("oMLX Remote Monitor").font(.headline)
                Text(status.title)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func metrics(_ snapshot: Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            detailRow("Model", snapshot.model ?? "—")

            if snapshot.generationTPS != nil || snapshot.prefillTPS != nil {
                HStack(spacing: 10) {
                    rate("Generation", snapshot.generationTPS)
                    rate("Prefill", snapshot.prefillTPS)
                }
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

private struct MonitorButtonStyle: ButtonStyle {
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
