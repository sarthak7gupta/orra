// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "Orra",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "OrraCore", targets: ["OrraCore"]),
        .executable(name: "OrraMac", targets: ["OrraMac"])
    ],
    targets: [
        .target(
            name: "OrraCore",
            path: "Sources/OrraCore"
        ),
        .executableTarget(
            name: "OrraMac",
            dependencies: ["OrraCore"],
            path: "Sources/OrraMac",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Carbon")
            ]
        ),
        .testTarget(
            name: "OrraCoreTests",
            dependencies: ["OrraCore"],
            path: "Tests/OrraCoreTests"
        ),
        .testTarget(
            name: "OrraMacTests",
            dependencies: ["OrraMac"],
            path: "Tests/OrraMacTests"
        )
    ]
)
