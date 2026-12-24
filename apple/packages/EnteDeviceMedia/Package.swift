// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "EnteDeviceMedia",
    platforms: [.iOS(.v16)],
    products: [.library(name: "EnteDeviceMedia", targets: ["EnteDeviceMedia"])],
    targets: [
        .target(name: "EnteDeviceMedia", resources: [.copy("PrivacyInfo.xcprivacy")])
    ]
)
