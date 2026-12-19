// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "DeskTabs",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "DeskTabsCore"),
        .executableTarget(name: "DeskTabs", dependencies: ["DeskTabsCore"]),
        // XCTest/swift-testing don't build with Command Line Tools only; checks run as `swift run DeskTabsCoreChecks`.
        .executableTarget(name: "DeskTabsCoreChecks", dependencies: ["DeskTabsCore"]),
    ]
)
