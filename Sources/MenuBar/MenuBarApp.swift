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
            guard arguments.count == 2 || (arguments.count == 3 && arguments[2] == "--dark") else {
                fail("Usage: OMLXRemoteMonitor --preview <path> [--dark]")
            }
            renderPreview(to: arguments[1], dark: arguments.count == 3)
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

    private static func renderPreview(to path: String, dark: Bool) {
        _ = NSApplication.shared
        let snapshot = Snapshot(
            phase: .generating,
            model: "Example-8B",
            generationTPS: 47.8,
            prefillTPS: 923.4,
            prefillPercent: 64,
            active: 2,
            queued: 1,
            memoryBytes: 12_884_901_888,
            unloadSeconds: nil
        )
        let renderer = ImageRenderer(content: PopoverContents(
            status: .live(snapshot),
            host: "mini.example.ts.net",
            dashboardURL: URL(string: "https://mini.example.ts.net/admin"),
            isPaused: false,
            refresh: {},
            togglePause: {},
            quit: {}
        )
        .background(.background)
        .environment(\.colorScheme, dark ? .dark : .light))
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
    }

    private func updateButton(_ status: MonitorStatus) {
        guard let button = item?.button else { return }
        let image = NSImage(systemSymbolName: status.symbol, accessibilityDescription: nil)
        image?.isTemplate = true
        button.image = image
        button.title = status.menuTitle
        button.imagePosition = status.menuTitle.isEmpty ? .imageOnly : .imageLeft
        button.toolTip = "oMLX Remote Monitor · \(status.title)"
        let metrics = status.menuTitle == status.title ? "" : status.menuTitle
        button.setAccessibilityLabel(["oMLX Remote Monitor", status.title, metrics].filter { !$0.isEmpty }.joined(separator: ", "))
    }

    @objc private func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
        } else if let button = item?.button {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    @objc nonisolated private func willSleep(_ notification: Notification) {
        Task { @MainActor [weak self] in self?.monitor.setSleeping(true) }
    }

    @objc nonisolated private func didWake(_ notification: Notification) {
        Task { @MainActor [weak self] in self?.monitor.setSleeping(false) }
    }
}
