// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ShadowrocketModeAssistant",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "ModeLinkCore", targets: ["ModeLinkCore"]),
        .library(name: "ModeLinkAX", targets: ["ModeLinkAX"]),
        .executable(name: "ShadowrocketModeAssistant", targets: ["ShadowrocketModeAssistant"]),
        .executable(name: "ModeLinkOfflineChecks", targets: ["ModeLinkOfflineChecks"]),
    ],
    targets: [
        .target(name: "ModeLinkCore"),
        .target(name: "ModeLinkAX", dependencies: ["ModeLinkCore"]),
        .executableTarget(
            name: "ShadowrocketModeAssistant",
            dependencies: ["ModeLinkCore", "ModeLinkAX"],
            path: "Sources/ShadowrocketModeAssistant"
        ),
        // Offline, synthetic checks. It imports only ModeLinkCore and never
        // imports AppKit, Accessibility, Shortcuts, or network code.
        .executableTarget(
            name: "ModeLinkOfflineChecks",
            dependencies: ["ModeLinkCore"]
        ),
    ]
)
