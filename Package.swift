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
    dependencies: [
        .package(url: "https://github.com/cayde-6/TinyASRSwift.git", from: "0.3.0"),
        .package(url: "https://github.com/maralski/gemma-embed-swift.git", from: "0.4.1")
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
            dependencies: [
                "RezkaCore",
                "RezkaPlayer",
                .product(name: "TinyASR", package: "TinyASRSwift"),
                .product(name: "GemmaEmbed", package: "gemma-embed-swift")
            ],
            path: "Sources/RezkaGlassApp",
            resources: [
                .copy("../../Shaders")
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("WebKit"),
                .linkedFramework("AVFoundation")
            ]
        ),
        .testTarget(
            name: "RezkaCoreTests",
            dependencies: ["RezkaCore", "RezkaPlayer"],
            path: "Tests/RezkaCoreTests"
        )
    ]
)
