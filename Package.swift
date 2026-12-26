// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Vigil",
    defaultLocalization: "ko",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "VigilCore", targets: ["VigilCore"]),
        .executable(name: "Vigil", targets: ["VigilApp"])
    ],
    targets: [
        .target(
            name: "VigilCore",
            path: "Sources/VigilCore",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("IOKit"),
                .linkedFramework("Foundation")
            ]
        ),
        .executableTarget(
            name: "VigilApp",
            dependencies: ["VigilCore"],
            path: "Sources/VigilApp",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .testTarget(
            name: "VigilCoreTests",
            dependencies: ["VigilCore"],
            path: "Tests/VigilCoreTests"
        )
    ]
)
