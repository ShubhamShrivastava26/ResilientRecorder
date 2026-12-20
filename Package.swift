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
        .library(name: "ResilientRecorderUpload", targets: ["ResilientRecorderUpload"]),
    ],
    targets: [
        .target(name: "ResilientRecorder"),
        .target(
            name: "ResilientRecorderUpload",
            dependencies: ["ResilientRecorder"]
        ),
        .testTarget(
            name: "ResilientRecorderTests",
            dependencies: ["ResilientRecorder"]
        ),
        .testTarget(
            name: "ResilientRecorderUploadTests",
            dependencies: ["ResilientRecorderUpload", "ResilientRecorder"]
        ),
    ]
)
