// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TestFleet",
    platforms: [
        .macOS(.v15),
        .iOS(.v17),
    ],
    products: [
        .library(name: "TestFleetFlags", targets: ["TestFleetFlags"]),
        .executable(name: "collect-apple", targets: ["AppleInventory"]),
        .executable(name: "beta-manager", targets: ["BetaManager"]),
        .library(name: "TestFleetCore", targets: ["TestFleetCore"]),
        .executable(name: "TestFleet", targets: ["TestFleet"]),
        .executable(name: "testfleet-cli", targets: ["TestFleetCLI"]),
    ],
    targets: [
        .target(name: "TestFleetFlags"),
        .testTarget(name: "TestFleetFlagsTests", dependencies:["TestFleetFlags"]),
        .executableTarget(name: "AppleInventory", dependencies: ["TestFleetCore"], path:"Feedback", sources:["main.swift"]),
        .executableTarget(name: "BetaManager", dependencies: ["TestFleetCore"]),
        .testTarget(name: "BetaManagerTests", dependencies: ["BetaManager"]),
        .target(
            name: "TestFleetCore",
            path: "Sources/TestFleetCore"
        ),
        .executableTarget(
            name: "TestFleet",
            dependencies: ["TestFleetCore"],
            path: "Sources/TestFleet",
            // SwiftPM marks the app as built for the oldest macOS it runs on, and macOS then draws the old controls.
            // This names a newer SDK, so every build gets Liquid Glass.
            linkerSettings: [.unsafeFlags(
                ["-Xlinker", "-platform_version", "-Xlinker", "macos", "-Xlinker", "15.0", "-Xlinker", "27.0"],
                .when(platforms: [.macOS])
            )]
        ),
        .executableTarget(
            name: "TestFleetCLI",
            dependencies: [
                "TestFleetCore",
            ],
            path: "Sources/TestFleetCLI"
        ),
        .testTarget(
            name: "TestFleetCoreTests",
            dependencies: [
                "TestFleetCore",
            ],
            path: "Tests/TestFleetCoreTests"
        ),
    ]
)
