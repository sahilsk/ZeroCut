// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ZeroCut",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "ZeroCut", targets: ["ZeroCut"]),   // the macOS app
        .executable(name: "zerocut-cli", targets: ["zerocut-cli"]),   // command line, macOS / Linux / Windows
    ],
    targets: [
        // Everything about cutting without re-encoding: ffmpeg arguments, MP4 track copying.
        // Foundation only, so it builds on every platform Swift runs on.
        .target(
            name: "ZeroCutCore",
            path: "Sources/ZeroCutCore",
            swiftSettings: [.unsafeFlags(["-enable-testing"])]
        ),
        .executableTarget(
            name: "ZeroCut",
            dependencies: ["ZeroCutCore"],
            path: "Sources/ZeroCut"
        ),
        .executableTarget(
            name: "zerocut-cli",
            dependencies: ["ZeroCutCore"],
            path: "Sources/zerocut-cli"
        ),
        .testTarget(
            name: "ZeroCutTests",
            dependencies: ["ZeroCutCore"],
            path: "Tests/ZeroCutTests"
        ),
    ]
)
