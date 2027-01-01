// swift-tools-version: 5.9
// The Swift runtime and Apple platform host library for Faber.

import PackageDescription

let package = Package(
    name: "FaberApple",
    platforms: [
        .macOS("15.0"),
        .iOS("18.0"),
        .tvOS("18.0"),
        .watchOS("11.0"),
        .visionOS("2.0"),
    ],
    products: [
        .library(
            name: "FaberRuntime",
            targets: ["FaberRuntime"]
        ),
        .library(
            name: "FaberApple",
            targets: ["FaberApple"]
        ),
    ],
    targets: [
        .target(
            name: "FaberRuntime",
            path: "Sources/FaberRuntime"
        ),
        .target(
            name: "FaberApple",
            dependencies: ["FaberRuntime"],
            path: "Sources/FaberApple",
            resources: [.copy("PrivacyInfo.xcprivacy")]
        ),
        .testTarget(
            name: "FaberRuntimeTests",
            dependencies: ["FaberRuntime"],
            path: "Tests/FaberRuntimeTests"
        ),
        .testTarget(
            name: "FaberAppleTests",
            dependencies: ["FaberApple", "FaberRuntime"],
            path: "Tests/FaberAppleTests"
        ),
    ]
)
