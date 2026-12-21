// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "RetextEngine",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "RetextEngine", targets: ["RetextEngine"])],
    targets: [
        .target(name: "RetextEngine", resources: [.copy("Resources")]),
        .executableTarget(name: "retext-cli", dependencies: ["RetextEngine"]),
    ]
)
