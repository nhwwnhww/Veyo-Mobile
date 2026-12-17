// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VeyoPhotoEngine",
    platforms: [
        .iOS(.v18)
    ],
    products: [
        .library(
            name: "VeyoPhotoEngine",
            targets: ["VeyoPhotoEngine"]
        )
    ],
    dependencies: [
        .package(path: "../VeyoMobileCore")
    ],
    targets: [
        .target(
            name: "VeyoPhotoEngine",
            dependencies: ["VeyoMobileCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
