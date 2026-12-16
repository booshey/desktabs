// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Desktab",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "DesktabCore"),
        .executableTarget(name: "Desktab", dependencies: ["DesktabCore"]),
        // XCTest/swift-testing don't build with Command Line Tools only; checks run as `swift run DesktabCoreChecks`.
        .executableTarget(name: "DesktabCoreChecks", dependencies: ["DesktabCore"]),
    ]
)
