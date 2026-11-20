// swift-tools-version: 5.8
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "ClipBar",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "ClipBar", targets: ["ClipBar"])
    ],
    dependencies: [],
    targets: [
        .executableTarget(
            name: "ClipBar",
            dependencies: [],
            path: "Sources/ClipBar",
            resources: []
        ),
        .testTarget(
            name: "ClipBarTests",
            dependencies: ["ClipBar"],
            path: "Tests/ClipBarTests"
        )
    ]
)
