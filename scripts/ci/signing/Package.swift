// swift-tools-version: 6.0
import PackageDescription

// Signs a small test app with the same code Violet ships. run.sh copies the sources in.
let package = Package(
    name: "SigningCheck",
    platforms: [.macOS(.v13)],
    dependencies: [.package(path: "../../../Dependencies/SideSign")],
    targets: [.executableTarget(name: "SigningCheck", dependencies: ["SideSign"], swiftSettings: [.swiftLanguageMode(.v5)])]
)
