// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "EnteWidgets",
    platforms: [.iOS(.v16)],
    products: [.library(name: "EnteWidgets", targets: ["EnteWidgets"])],
    targets: [
        .target(name: "EnteWidgets"),
        .testTarget(name: "EnteWidgetsTests", dependencies: ["EnteWidgets"]),
    ]
)
