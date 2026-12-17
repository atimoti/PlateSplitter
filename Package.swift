// swift-tools-version: 5.9 A
import PackageDescription

let package = Package(
    name: "PlateSplitter",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "PlateSplitter", targets: ["PlateSplitter"])
    ],
    targets: [
        .executableTarget(
            name: "PlateSplitter",
            path: "Sources/PlateSplitter"
        )
    ]
)
