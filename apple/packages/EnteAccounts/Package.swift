// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "EnteAccounts",
    platforms: [.iOS(.v16)],
    products: [
        .library(name: "EnteAccountsUI", targets: ["EnteAccountsUI"]),
        .library(name: "EnteAccounts", targets: ["EnteAccounts"]),
    ],
    dependencies: [.package(path: "../EnteComponents"), .package(path: "../EnteKeychain")],
    targets: [
        .target(name: "EnteAccountsUI", dependencies: ["EnteComponents"]),
        .target(name: "EnteAccounts", dependencies: ["accountsFFI", "EnteKeychain"]),
        .systemLibrary(name: "accountsFFI", path: "Bindings"),
    ]
)
