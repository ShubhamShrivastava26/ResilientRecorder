// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "ResilientRecorder",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(name: "ResilientRecorder", targets: ["ResilientRecorder"]),
    ],
    targets: [
        .target(name: "ResilientRecorder"),
        .testTarget(
            name: "ResilientRecorderTests",
            dependencies: ["ResilientRecorder"]
        ),
    ]
)
