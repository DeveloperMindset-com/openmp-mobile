// swift-tools-version:5.9
import PackageDescription

let version = "23.1.7"
let checksum = "fa728c37eff4eff85a6e70d35efd0daf056a9a7d8ed9095ee880d705d19501b3"
 
let package = Package(
    name: "OpenMP",
    platforms: [
        .macOS(.v12),
        .iOS(.v15),
        .tvOS(.v15),
        .watchOS(.v9),
        .visionOS(.v1)
    ],
    products: [
        .library(
            name: "OpenMP",
            targets: ["OpenMP"]),
    ],
    dependencies: [],
    targets: [
        .binaryTarget(
            name: "OpenMP",
            url: "https://github.com/DeveloperMindset-com/openmp-mobile/releases/download/v\(version)/openmp.xcframework.zip",
            checksum: checksum
        )
    ]
)
