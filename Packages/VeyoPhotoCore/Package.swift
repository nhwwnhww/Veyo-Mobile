// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VeyoPhotoCore",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
    ],
    products: [
        .library(
            name: "VeyoPhotoCore",
            targets: ["VeyoPhotoCore"]
        ),
    ],
    targets: [
        .target(
            name: "VeyoPhotoCore"
        ),
    ]
)
