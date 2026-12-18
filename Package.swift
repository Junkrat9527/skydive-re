// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ScreenPilot",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "ScreenPilotCore", targets: ["ScreenPilotCore"]),
        .executable(name: "screenpilot", targets: ["screenpilot"])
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
            name: "ScreenPilotCore",
            dependencies: ["VoiceExceptionGuard"],
            path: "Sources/ScreenPilotCore",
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
                .linkedFramework("Carbon")
            ]
        ),
        .executableTarget(
            name: "screenpilot",
            dependencies: ["ScreenPilotCore"],
            path: "Sources/screenpilot"
        )
    ]
)
