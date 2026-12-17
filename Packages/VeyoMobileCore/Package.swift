// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VeyoMobileCore",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
    ],
    products: [
        .library(
            name: "VeyoMobileCore",
            targets: ["VeyoMobileCore"]
        ),
    ],
    targets: [
        .target(
            name: "VeyoMobileCore"
        ),
        .testTarget(
            name: "VeyoMobileCoreTests",
            dependencies: ["VeyoMobileCore"]
        ),
    ]
)
