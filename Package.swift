// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SkydiveRE",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "SkydiveRECore", targets: ["SkydiveRECore"]),
        .executable(name: "skydive-re", targets: ["SkydiveRE"])
    ],
    targets: [
        .target(
            name: "VoiceExceptionGuard",
            path: "Sources/VoiceExceptionGuard",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("AVFoundation")
            ]
        ),
        .target(
            name: "SkydiveRECore",
            dependencies: ["VoiceExceptionGuard"],
            path: "Sources/SkydiveRECore",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreImage"),
                .linkedFramework("ImageIO"),
                .linkedFramework("LocalAuthentication"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Speech"),
                .linkedFramework("Carbon"),
                .linkedLibrary("sqlite3")
            ]
        ),
        .executableTarget(
            name: "SkydiveRE",
            dependencies: ["SkydiveRECore"],
            path: "Sources/SkydiveRE"
        )
    ]
)
