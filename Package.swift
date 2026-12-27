// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Supurgec",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "CRemoveFile"),
        .executableTarget(
            name: "Supurgec",
            dependencies: ["CRemoveFile"],
            path: "Sources/Supurgec"
        ),
        .testTarget(name: "SupurgecTests", dependencies: ["Supurgec"])
    ]
)
