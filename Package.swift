// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "OMLXRemoteMonitor",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "OMLXRemoteMonitor", targets: ["MenuBar"]),
        .executable(name: "omlx-monitor-relay", targets: ["Relay"])
    ],
    targets: [
        .target(name: "MonitorCore"),
        .executableTarget(name: "Relay", dependencies: ["MonitorCore"]),
        .executableTarget(name: "MenuBar", dependencies: ["MonitorCore"]),
        .testTarget(name: "MonitorCoreTests", dependencies: ["MonitorCore"]),
        .testTarget(name: "RelayTests", dependencies: ["Relay"])
    ]
)
