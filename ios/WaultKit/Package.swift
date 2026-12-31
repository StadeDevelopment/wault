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
        .package(name: "apple-shared", path: "../../../apple-shared-tor")
    ],
    targets: [
        .target(
            name: "WaultKit",
            dependencies: [
                .product(name: "StadeCrypto", package: "apple-shared"),
                .product(name: "StadeStorage", package: "apple-shared"),
                .product(name: "StadeSecurity", package: "apple-shared"),
                .product(name: "StadeUI", package: "apple-shared"),
                .product(name: "StadeTor", package: "apple-shared")
            ],
            resources: [
                .process("Resources/en.lproj"),
                .process("Resources/tr.lproj"),
                .copy("Resources/Licenses")
            ]
        ),
        .testTarget(
            name: "WaultKitTests",
            dependencies: ["WaultKit", .product(name: "StadeTor", package: "apple-shared")],
            resources: [.copy("Golden")]
        )
    ]
)
