// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "EnteLocalMediaUnstable",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "EnteLocalMediaUnstable", targets: ["EnteLocalMediaUnstable"])
    ],
    targets: [
        .target(name: "EnteLocalMediaUnstable", dependencies: ["local_media_unstableFFI"]),
        .systemLibrary(name: "local_media_unstableFFI", path: "Bindings"),
    ]
)
