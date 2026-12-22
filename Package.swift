// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "LoopbackHealthSDK",
    platforms: [.iOS(.v18), .macOS(.v15), .watchOS(.v11)],
    products: [
        // Signing in to a Loopback Server and every typed request to it.
        .library(name: "LoopbackAPI", targets: ["LoopbackAPI"]),
        // Reads Apple Health and keeps the server up to date. iPhone only.
        .library(name: "LoopbackHealth", targets: ["LoopbackHealth"]),
        // Puts planned sessions on the Apple Watch. iPhone only.
        .library(name: "LoopbackWorkouts", targets: ["LoopbackWorkouts"]),
    ],
    targets: [
        .target(name: "LoopbackAPI"),
        .target(name: "LoopbackHealth", dependencies: ["LoopbackAPI"]),
        .target(name: "LoopbackWorkouts", dependencies: ["LoopbackAPI"]),
        .testTarget(name: "LoopbackAPITests", dependencies: ["LoopbackAPI"]),
        .testTarget(name: "LoopbackHealthTests", dependencies: ["LoopbackHealth"]),
        .testTarget(name: "LoopbackWorkoutsTests", dependencies: ["LoopbackWorkouts"]),
        // Runs against a real server; skipped unless LOOPBACK_TEST_SERVER is set.
        .testTarget(name: "ServerContractTests", dependencies: ["LoopbackAPI"]),
    ],
    swiftLanguageModes: [.v6]
)
