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
        )
    ],
    swiftLanguageVersions: [.v5]
)
