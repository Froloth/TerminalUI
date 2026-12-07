// swift-tools-version: 6.2
import PackageDescription

let strict: [SwiftSetting] = [
    .treatAllWarnings(as: .error),
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("InternalImportsByDefault"),
    .enableUpcomingFeature("MemberImportVisibility")
]

let package = Package(
    name: "TerminalUI",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "TerminalUI", targets: ["TerminalUI"]),
        .library(name: "TerminalDriver", targets: ["TerminalDriver"])
    ],
    targets: [
        // Pure SwiftUI-faithful declarative graph, layout, shaping, diff encoding, and background actors.
        .target(name: "TerminalUI", swiftSettings: strict),
        // POSIX raw terminal, input sequence parser, PTY host, and DECSET frame writer.
        .target(name: "TerminalDriver", dependencies: ["TerminalUI"], swiftSettings: strict),

        .testTarget(name: "TerminalUITests", dependencies: ["TerminalUI"], swiftSettings: strict),
        .testTarget(name: "TerminalDriverTests", dependencies: ["TerminalUI", "TerminalDriver"], swiftSettings: strict)
    ]
)
