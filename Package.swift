// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Ausguck",
    platforms: [.macOS(.v26), .iOS(.v18)],
    products: [
        // The receiver app (Empfaenger/) links this from its Xcode project.
        .library(name: "AusguckKit", targets: ["AusguckKit"]),
    ],
    targets: [
        // Wire protocol, pairing, peer filter, storage rules. No UI, shared with the receiver.
        .target(name: "AusguckKit"),
        .executableTarget(
            name: "Ausguck",
            dependencies: ["AusguckKit"],
            // App code runs on the main thread unless you say otherwise.
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .testTarget(name: "AusguckKitTests", dependencies: ["AusguckKit"]),
    ]
)
