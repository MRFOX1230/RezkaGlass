// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "RezkaGlass",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "RezkaCore", targets: ["RezkaCore"]),
        .library(name: "RezkaPlayer", targets: ["RezkaPlayer"]),
        .executable(name: "RezkaGlassApp", targets: ["RezkaGlassApp"])
    ],
    targets: [
        .target(
            name: "CMPVBridge",
            path: "Sources/CMPVBridge",
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("include"),
                .define("GL_SILENCE_DEPRECATION")
            ]
        ),
        .target(
            name: "RezkaCore",
            path: "Sources/RezkaCore",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("Security")
            ]
        ),
        .target(
            name: "RezkaPlayer",
            dependencies: ["CMPVBridge", "RezkaCore"],
            path: "Sources/RezkaPlayer",
            swiftSettings: [
                .define("GL_SILENCE_DEPRECATION")
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("Metal"),
                .linkedFramework("OpenGL")
            ]
        ),
        .executableTarget(
            name: "RezkaGlassApp",
            dependencies: ["RezkaCore", "RezkaPlayer"],
            path: "Sources/RezkaGlassApp",
            resources: [
                .copy("../../Shaders")
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("WebKit")
            ]
        ),
        .testTarget(
            name: "RezkaCoreTests",
            dependencies: ["RezkaCore", "RezkaPlayer"],
            path: "Tests/RezkaCoreTests"
        )
    ]
)
