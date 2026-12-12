// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "TokenBar",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "TokenBarCore", targets: ["TokenBarCore"]),
        .executable(name: "TokenBar", targets: ["TokenBar"]),
    ],
    dependencies: [
        .package(url: "https://github.com/erincatto/box2d.git", exact: "3.2.0"),
        .package(
            url: "https://github.com/zats/Vortex",
            revision: "ef5392088d4aeb255c4eee83157dbdafcd31bf07"),
    ],
    targets: [
        .target(
            name: "CWorkBuddySand",
            dependencies: [.product(name: "box2d", package: "box2d")]),
        .target(
            name: "TokenBarCore",
            dependencies: [],
            resources: [.process("Portal"), .process("Themes")],
            swiftSettings: [
                .enableUpcomingFeature("StrictConcurrency"),
            ]),
        .executableTarget(
            name: "TokenBar",
            dependencies: [
                "CWorkBuddySand",
                "TokenBarCore",
                .product(name: "Vortex", package: "Vortex"),
            ],
            resources: [
                .process("Resources"),
            ],
            swiftSettings: [
                .enableUpcomingFeature("StrictConcurrency"),
            ]),
        .testTarget(
            name: "TokenBarCoreTests",
            dependencies: ["TokenBarCore"],
            swiftSettings: [
                .enableUpcomingFeature("StrictConcurrency"),
                .enableExperimentalFeature("SwiftTesting"),
            ]),
        .testTarget(
            name: "TokenBarTests",
            dependencies: ["TokenBar", "CWorkBuddySand"],
            swiftSettings: [
                .enableUpcomingFeature("StrictConcurrency"),
                .enableExperimentalFeature("SwiftTesting"),
            ]),
    ],
    cxxLanguageStandard: .cxx17)
