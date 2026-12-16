// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "VentusAccuWeather",
    platforms: [
        .iOS(.v26),
        .macOS(.v26),
        .tvOS(.v26),
        .visionOS(.v26),
        .watchOS(.v26)
    ],
    products: [
        .library(name: "VentusAccuWeather", targets: ["VentusAccuWeather"]),
    ],
    dependencies: [
        .package(url: "https://github.com/forescoop/ventus-core.git", branch: "dev"),
    ],
    targets: [
        .target(
            name: "VentusAccuWeather",
            dependencies: [.product(name: "Ventus", package: "ventus-core")],
            path: "Sources/VentusAccuWeather",
            resources: [.process("Resources")]),
        .testTarget(
            name: "VentusAccuWeatherTests",
            dependencies: ["VentusAccuWeather", .product(name: "Ventus", package: "ventus-core")],
            path: "Tests/VentusAccuWeatherTests"),
    ]
)
