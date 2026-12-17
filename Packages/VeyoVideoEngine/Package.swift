// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VeyoVideoEngine",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
    ],
    products: [
        .library(
            name: "VeyoVideoEngine",
            targets: ["VeyoVideoEngine"]
        ),
    ],
    dependencies: [
        .package(path: "../VeyoMobileCore"),
    ],
    targets: [
        .target(
            name: "CCRMBridge",
            publicHeadersPath: "include"
        ),
        .target(
            name: "VeyoVideoEngine",
            dependencies: [
                "VeyoMobileCore",
                "CCRMBridge",
            ]
        ),
        .testTarget(
            name: "VeyoVideoEngineTests",
            dependencies: [
                "VeyoVideoEngine",
                "VeyoMobileCore",
            ]
        ),
    ]
)
