// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AgyAccountSwitcher",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "AgyAccountSwitcher", targets: ["AgyAccountSwitcher"])],
    targets: [
        .executableTarget(name: "AgyAccountSwitcher"),
        .testTarget(name: "AgyAccountSwitcherTests", dependencies: ["AgyAccountSwitcher"]),
    ]
)
