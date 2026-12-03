// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LineVoIPRecorder",
    defaultLocalization: "zh-Hant",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "VoipRecorderCore", targets: ["VoipRecorderCore"]),
        .executable(name: "LineVoIPRecorder", targets: ["VoipRecorderApp"])
    ],
    targets: [
        .target(
            name: "CAudioRingBuffer",
            path: "Sources/CAudioRingBuffer",
            publicHeadersPath: "include"
        ),
        .target(
            name: "VoipRecorderCore",
            dependencies: ["CAudioRingBuffer"],
            path: "Sources/VoipRecorderCore",
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("AppKit"),
                .linkedFramework("Speech"),
                .linkedFramework("CoreMedia")
            ]
        ),
        .executableTarget(
            name: "VoipRecorderApp",
            dependencies: ["VoipRecorderCore"],
            path: "Sources/VoipRecorderApp"
        ),
        .testTarget(
            name: "VoipRecorderCoreTests",
            dependencies: ["VoipRecorderCore"],
            path: "Tests/VoipRecorderCoreTests"
        )
    ]
)
