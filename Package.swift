// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "PRWatch",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "HookKit",
            path: "Sources/HookKit"
        ),
        .executableTarget(
            name: "PRWatchHook",
            dependencies: ["HookKit"],
            path: "Sources/PRWatchHook"
        ),
        .executableTarget(
            name: "PRWatch",
            dependencies: ["HookKit"],
            path: "Sources/PRWatch"
        ),
        .testTarget(
            name: "PRWatchTests",
            dependencies: ["PRWatch", "HookKit"],
            path: "Tests/PRWatchTests"
        ),
    ],
    swiftLanguageModes: [.v5]
)
