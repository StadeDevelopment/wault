// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "WaultKit",
    defaultLocalization: "en",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "WaultKit", targets: ["WaultKit"])
    ],
    dependencies: [
        .package(path: "../../../apple-shared")
    ],
    targets: [
        .target(
            name: "WaultKit",
            dependencies: [
                .product(name: "StadeCrypto", package: "apple-shared"),
                .product(name: "StadeStorage", package: "apple-shared"),
                .product(name: "StadeSecurity", package: "apple-shared"),
                .product(name: "StadeUI", package: "apple-shared")
            ],
            resources: [
                .process("Resources/en.lproj"),
                .process("Resources/tr.lproj"),
                .copy("Resources/Licenses")
            ]
        ),
        .testTarget(
            name: "WaultKitTests",
            dependencies: ["WaultKit"],
            resources: [.copy("Golden")]
        )
    ]
)
