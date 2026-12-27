// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SuperNotch",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "SuperNotch", targets: ["SuperNotch"])
    ],
    targets: [
        .executableTarget(
            name: "SuperNotch",
            path: "Sources/SuperNotch"
        )
    ]
)
