// swift-tools-version: 5.9
// INPUT: SwiftPM manifest declaring TokenMonitorCore library, TokenMonitorApp executable, and TokenMonitorCoreTests.
// OUTPUT: Builds native macOS 14+ binary linked with AppKit, SwiftUI, Charts, UserNotifications, and libsqlite3.
// POS: Root SwiftPM build specification for Odo.

import PackageDescription

let package = Package(
    name: "TokenMonitor",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "TokenMonitorCore", targets: ["TokenMonitorCore"]),
        .executable(name: "TokenMonitor", targets: ["TokenMonitorApp"]),
        .executable(name: "odo-cli", targets: ["TokenBarCLI"])
    ],
    targets: [
        .target(
            name: "TokenMonitorCore",
            path: "Sources/TokenMonitorCore",
            exclude: ["GEMINI.md"],
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .executableTarget(
            name: "TokenMonitorApp",
            dependencies: ["TokenMonitorCore"],
            path: "Sources/TokenMonitorApp",
            exclude: ["GEMINI.md"]
        ),
        .executableTarget(
            name: "TokenBarCLI",
            dependencies: ["TokenMonitorCore"],
            path: "Sources/TokenBarCLI"
        ),
        .testTarget(
            name: "TokenMonitorCoreTests",
            dependencies: ["TokenMonitorCore"],
            path: "Tests/TokenMonitorCoreTests"
        )
    ]
)
