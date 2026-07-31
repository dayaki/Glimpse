// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Glimpse",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
        .tvOS(.v17),
        .watchOS(.v10),
        .visionOS(.v1),
    ],
    products: [
        .library(name: "Glimpse", targets: ["Glimpse"]),
    ],
    targets: [
        .target(
            name: "Glimpse",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "GlimpseTests",
            dependencies: ["Glimpse"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
