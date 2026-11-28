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
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle.git", from: "2.10.1")
    ],
    targets: [
        .executableTarget(
            name: "ClipBar",
            dependencies: [.product(name: "Sparkle", package: "Sparkle")],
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
