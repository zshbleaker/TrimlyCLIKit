// swift-tools-version: 6.2
import PackageDescription

// What "Approachable Concurrency" turns on in an Xcode project, so that a project
// which compiles these sources itself gets the same semantics.
let swiftSettings: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("MemberImportVisibility"),
]

let package = Package(
    name: "TrimlyCLIKit",
    platforms: [.macOS(.v26)],
    products: [
        // Dynamic, and only dynamic: the app embeds one framework, and the app
        // and the command-line tool inside it both load that file.
        .library(name: "TrimlyCLIKit", type: .dynamic, targets: ["TrimlyCLIKit"]),
    ],
    targets: [
        .target(name: "TrimlyCLIKit", swiftSettings: swiftSettings),
        // Frames, sockets, locks: no signed process needed.
        .testTarget(name: "TransportTests", dependencies: ["TrimlyCLIKit"], swiftSettings: swiftSettings),
        .testTarget(
            name: "TrimlyCLIKitTests", dependencies: ["TrimlyCLIKit"],
            resources: [.copy("Protocol/Samples")], swiftSettings: swiftSettings
        ),
    ],
    swiftLanguageModes: [.v6]
)
