// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ReelCopy",
    platforms: [
        .macOS(.v12)
    ],
    products: [
        .executable(name: "ReelCopy", targets: ["ReelCopy"])
    ],
    targets: [
        .executableTarget(
            name: "ReelCopy",
            path: "Sources/ReelCopy"
        ),
        .testTarget(
            name: "ReelCopyTests",
            dependencies: ["ReelCopy"],
            path: "Tests/Portable",
            exclude: ["Run.swift", "WindowsSHA256.swift"]
        )
    ],
    swiftLanguageVersions: [.v5]
)
