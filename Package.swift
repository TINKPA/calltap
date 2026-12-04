// swift-tools-version: 6.0
import PackageDescription

// All logic lives here so `swift test` runs on CI without a GUI.
// The menu bar app (App/) is a thin target on top of `Recording`.
// Dependency direction: CallTapCore ← AudioCapture, Detection, Library,
// Transcription, Summary, Hooks ← Recording ← App / calltap-cli.

let package = Package(
    name: "calltap",
    defaultLocalization: "en",
    platforms: [.macOS("14.4")],
    products: [
        .library(name: "Recording", targets: ["Recording"]),
        .executable(name: "calltap", targets: ["calltap-cli"]),
    ],
    targets: [
        .target(name: "CallTapCore"),
        .target(name: "AudioCapture", dependencies: ["CallTapCore"]),
        .target(name: "Detection", dependencies: ["CallTapCore"],
                resources: [.process("Resources")]),
        .target(name: "Library", dependencies: ["CallTapCore"]),
        .target(name: "Transcription", dependencies: ["CallTapCore"]),
        .target(name: "Summary", dependencies: ["CallTapCore"]),
        .target(name: "Hooks", dependencies: ["CallTapCore"]),
        .target(name: "Recording", dependencies: [
            "CallTapCore", "AudioCapture", "Detection", "Library",
            "Transcription", "Summary", "Hooks",
        ]),
        .executableTarget(name: "calltap-cli", dependencies: [
            "CallTapCore", "AudioCapture", "Detection", "Library", "Recording",
        ]),

        .testTarget(name: "CallTapCoreTests", dependencies: ["CallTapCore"]),
        .testTarget(name: "AudioCaptureTests", dependencies: ["AudioCapture"]),
        .testTarget(name: "DetectionTests", dependencies: ["Detection"],
                    resources: [.copy("Fixtures")]),
        .testTarget(name: "LibraryTests", dependencies: ["Library"]),
        .testTarget(name: "TranscriptionTests", dependencies: ["Transcription"]),
        .testTarget(name: "SummaryTests", dependencies: ["Summary"]),
        .testTarget(name: "HooksTests", dependencies: ["Hooks"]),
        .testTarget(name: "RecordingTests", dependencies: ["Recording"]),
    ]
)
