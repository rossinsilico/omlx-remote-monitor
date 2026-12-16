import AppKit
import Combine
import MonitorCore
import SwiftUI

@main
@MainActor
struct MenuBarApp {
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.first == "--preview" {
            let flags = Set(arguments.dropFirst(2))
            guard arguments.count >= 2, flags.isSubset(of: ["--dark", "--last", "--ready", "--prefill", "--meter"]),
                  flags.intersection(["--last", "--ready", "--prefill"]).count <= 1 else {
                fail("Usage: OMLXRemoteMonitor --preview <path> [--dark] [--last|--ready|--prefill] [--meter]")
            }
            renderPreview(to: arguments[1], flags: flags)
            return
        }
        if arguments.first == "--check" {
            guard arguments.count == 1 || arguments == ["--check", "-"] else {
                fail("Usage: OMLXRemoteMonitor --check [-]")
            }
            checkConnection(fromStdin: arguments.count == 2)
        }

        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    private static func checkConnection(fromStdin: Bool) -> Never {
        Task.detached {
            do {
                let client = try fromStdin
                    ? MonitorClient.configured(data: FileHandle.standardInput.readDataToEndOfFile())
                    : MonitorClient.configured()
                let snapshot = try await client.fetch()
                var output = try JSONEncoder().encode(snapshot)
                output.append(0x0A)
                FileHandle.standardOutput.write(output)
                exit(EXIT_SUCCESS)
            } catch {
                fail("Could not check oMLX status. Check the client setup and Tailscale connection.")
            }
        }
        dispatchMain()
    }

    private static func renderPreview(to path: String, flags: Set<String>) {
        _ = NSApplication.shared
        let last = LastRun(model: "Example-8B", prefillTPS: 751.7, generationTPS: 66.4, isEstimated: false)
        let live = flags.isDisjoint(with: ["--last", "--ready"])
        let reading = flags.contains("--prefill")
        let snapshot = Snapshot(
            phase: reading ? .prefilling : live ? .generating : .ready,
            model: "Example-8B",
            generationTPS: live && !reading ? 47.8 : nil,
            prefillTPS: live ? 923.4 : nil,
            prefillPercent: live ? 64 : nil,
            active: reading ? 1 : live ? 2 : 0,
            queued: live ? 1 : 0,
            memoryBytes: 12_884_901_888,
            unloadSeconds: live ? nil : 283,
            lastRun: last
        )
        let renderer = ImageRenderer(content: VStack(spacing: 0) {
            if flags.contains("--meter") {
                Label(snapshot.menuTitle, systemImage: MonitorStatus.live(snapshot).symbol)
                    .font(.system(size: 13, weight: .medium)).monospacedDigit()
                    .padding(.vertical, 6)
                Divider()
            }
            PopoverContents(
                status: .live(snapshot), host: "mini.example.ts.net",
                dashboardURL: URL(string: "https://mini.example.ts.net/admin"),
                isPaused: false, refresh: {}, togglePause: {}, quit: {},
                showingLast: flags.contains("--last")
            )
        }
        .background(.background)
        .environment(\.colorScheme, flags.contains("--dark") ? .dark : .light))
        renderer.scale = 2

        guard let image = renderer.cgImage,
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            fail("Could not render the monitor preview.")
        }
        do {
            try png.write(to: URL(fileURLWithPath: path), options: .atomic)
        } catch {
            fail("Could not save the monitor preview. \(error.localizedDescription)")
        }
    }

    private nonisolated static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(EXIT_FAILURE)
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
    private let monitor = Monitor()
    private let popover = NSPopover()
    private var item: NSStatusItem?
    private var statusObserver: AnyCancellable?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(togglePopover)
        self.item = item

        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: MonitorPopover(monitor: monitor))

        statusObserver = monitor.$status.sink { [weak self] status in self?.updateButton(status) }

        let notifications = NSWorkspace.shared.notificationCenter
        notifications.addObserver(self, selector: #selector(willSleep), name: NSWorkspace.willSleepNotification, object: nil)
        notifications.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
        monitor.refresh()
        if case .setup = monitor.status {
            DispatchQueue.main.async { self.togglePopover() }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !popover.isShown { togglePopover() }
        return true
    }

    private func updateButton(_ status: MonitorStatus) {
        guard let button = item?.button else { return }
        let symbol = NSImage(systemSymbolName: status.symbol, accessibilityDescription: nil)
        symbol?.isTemplate = true
        button.image = symbol
        button.title = status.menuTitle
        button.imagePosition = status.menuTitle.isEmpty ? .imageOnly : .imageLeft
        let snapshot = status.snapshot
        let current = [status.title, snapshot?.model, status.menuTitle == status.title ? nil : status.menuTitle]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        let details = ["oMLX Remote Monitor", current, snapshot?.lastRun?.summary].compactMap { $0 }
        button.toolTip = details.joined(separator: "\n")
        button.setAccessibilityLabel(details.joined(separator: ", "))
    }

    @objc private func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
        } else if let button = item?.button {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    @objc nonisolated private func willSleep(_ notification: Notification) {
        Task { @MainActor [weak self] in self?.monitor.setSleeping(true) }
    }

    @objc nonisolated private func didWake(_ notification: Notification) {
        Task { @MainActor [weak self] in self?.monitor.setSleeping(false) }
    }
}
