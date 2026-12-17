// swift-tools-version:5.9
// ShellCore: everything in the watch app that doesn't need watchOS. It builds
// and tests on macOS and Linux, so the state machine, persistence and API
// contract are verified without a simulator.
import PackageDescription

let package = Package(
    name: "ShellCore",
    platforms: [.watchOS(.v10), .macOS(.v13), .iOS(.v17)],
    products: [.library(name: "ShellCore", targets: ["ShellCore"])],
    targets: [
        .target(name: "ShellCore"),
        .testTarget(name: "ShellCoreTests", dependencies: ["ShellCore"]),
    ]
)
