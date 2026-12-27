// swift-tools-version: 5.10
import PackageDescription

// The app is built by Floating.xcodeproj. Test the platform-independent sources without a TV.
let package = Package(
    name: "BiliCore",
    platforms: [.macOS(.v13), .tvOS(.v17)],
    targets: [
        .target(name: "BiliCore", path: "Core"),
        .testTarget(name: "BiliCoreTests", dependencies: ["BiliCore"], path: "Tests")
    ]
)
