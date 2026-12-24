// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "DeskTabs",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.1"),
    ],
    targets: [
        .target(name: "DeskTabsCore"),
        .executableTarget(
            name: "DeskTabs",
            dependencies: ["DeskTabsCore", .product(name: "Sparkle", package: "Sparkle")],
            // bundle.sh puts Sparkle.framework in the app's Contents/Frameworks.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        // XCTest/swift-testing don't build with Command Line Tools only; checks run as `swift run DeskTabsCoreChecks`.
        .executableTarget(name: "DeskTabsCoreChecks", dependencies: ["DeskTabsCore"]),
    ]
)
