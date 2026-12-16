// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "EnteAccounts",
    platforms: [.iOS(.v16)],
    products: [.library(name: "EnteAccountsUI", targets: ["EnteAccountsUI"])],
    dependencies: [.package(path: "../EnteComponents")],
    targets: [.target(name: "EnteAccountsUI", dependencies: ["EnteComponents"])]
)
