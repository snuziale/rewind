// swift-tools-version:5.9
import PackageDescription

// RewindCore is the non-UI half of the app (frame store, encoder, clip export,
// settings). The Xcode app target compiles the same files directly; this package
// exists so they can be unit-tested with `swift test`, without launching the app
// or needing screen recording permission.
let package = Package(
    name: "RewindCore",
    platforms: [.macOS("12.3")],
    targets: [
        .target(
            name: "RewindCore",
            path: "Rewind/Core",
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
        ),
        .testTarget(
            name: "RewindCoreTests",
            dependencies: ["RewindCore"],
            path: "Tests/RewindCoreTests"
        ),
    ]
)
