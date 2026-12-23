// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "EnteKeychain",
    platforms: [.iOS(.v16)],
    products: [.library(name: "EnteKeychain", targets: ["EnteKeychain"])],
    targets: [.target(name: "EnteKeychain")]
)
