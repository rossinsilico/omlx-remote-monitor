import AppKit
import MonitorCore
import SwiftUI

struct ConnectionView: View {
    let isLocal: Bool
    let canGoBack: Bool
    let connected: () -> Void
    let close: () -> Void
    @State private var code = ""
    @State private var working = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(nsImage: Brand.icon).resizable().frame(width: 46, height: 46)
                    .padding(.leading, -4).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("oMLX Remote Monitor").font(.headline)
                    Text(canGoBack ? "Connection" : "Choose a Mac to monitor")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Divider()
            if isLocal {
                Label("Share this Mac", systemImage: "network").font(.headline)
                Text("Enable private Tailscale Serve on port 8443 and copy a reusable, read-only code. Only share it with trusted devices.")
                Button("Enable sharing & copy code") { perform { try await share() } }
                Button("Repair local connection") { perform { try await connect(local: true) } }
                    .help("Start the local relay without changing Tailscale sharing")
            } else {
                Label("This Mac", systemImage: "desktopcomputer").font(.headline)
                Text("If oMLX runs here, install a local read-only relay at login. You can share it later.")
                Button("Monitor this Mac") { perform { try await connect(local: true) } }
            }
            Divider()
            Label("Another Mac", systemImage: "laptopcomputer").font(.headline)
            Text("On the Mac running oMLX, open Connection and copy its pairing code.")
            HStack {
                SecureField("Pairing code", text: $code)
                    .onSubmit { if !code.isEmpty { perform { try await connect(local: false) } } }
                Button("Paste") {
                    let pasted = NSPasteboard.general.string(forType: .string) ?? ""
                    guard (try? MonitorClient.paired(code: pasted)) != nil else {
                        message = "Copy a pairing code from the other Mac first."
                        return
                    }
                    message = nil
                    code = pasted
                }
            }
            if let message {
                Text(message).font(.caption).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if canGoBack {
                    Button("Back", action: close)
                } else {
                    Button("Quit") { NSApp.terminate(nil) }
                }
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Button("Connect") { perform { try await connect(local: false) } }
                    .disabled(code.isEmpty).buttonStyle(.borderedProminent)
            }
        }
        .disabled(working)
        .font(.subheadline)
        .padding(16)
        .frame(width: 320)
        .fixedSize(horizontal: false, vertical: true)
        .onDisappear { code = "" }
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard !working else { return }
        working = true
        message = nil
        Task { @MainActor in
            defer { working = false }
            do { try await action() }
            catch let error as SetupError { message = error.description }
            catch MonitorError.configuration { message = "Check the pairing code and private configuration folder." }
            catch MonitorError.unauthorized { message = "Code rejected. Copy a new code from the other Mac." }
            catch { message = "Cannot connect. Check that oMLX and the relay are running and Tailscale is connected." }
        }
    }

    private func connect(local: Bool) async throws {
        if local { _ = try await Self.installRelay(share: false) }
        let dashboard = try? MonitorClient.configured().dashboardURL
        let client = try local ? MonitorClient.local() : MonitorClient.paired(code: code, preservingDashboard: dashboard)
        _ = try await client.fetch()
        try client.save()
        code = ""
        connected()
    }

    private func share() async throws {
        let host = try await Self.installRelay(share: true)
        let value = try MonitorClient.pairingCode(host: host)
        let clipboard = NSPasteboard.general
        clipboard.clearContents()
        clipboard.declareTypes([.string, .init("org.nspasteboard.ConcealedType")], owner: nil)
        guard clipboard.setString(value, forType: .string) else {
            throw SetupError(description: "Sharing is on. Copy the code again.")
        }
        message = "Copied. Paste the code on your other Mac."
    }

    private struct SetupError: Error { let description: String }

    // Both GUI and command-line setup run the same signed bundle's installer.
    private nonisolated static func installRelay(share: Bool) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            guard let script = Bundle.main.url(forResource: "install-relay", withExtension: "sh", subdirectory: "scripts")
            else { throw SetupError(description: "Open the installed app to set up the relay.") }
            let task = Process()
            let output = Pipe()
            task.executableURL = URL(fileURLWithPath: "/bin/bash")
            task.arguments = [script.path, share ? "--share" : "--local"]
            task.standardInput = FileHandle.nullDevice
            task.standardOutput = output
            task.standardError = FileHandle.nullDevice
            try task.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            guard task.terminationStatus == 0 else {
                throw SetupError(description: share
                    ? "Check Tailscale, HTTPS and port 8443. Existing services won’t be replaced."
                    : "Check oMLX, its API key and local port 18082, then try again.")
            }
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }.value
    }
}
