// swift-tools-version: 6.0
//
// PianoEar: the listening engine for Piano Teacher.
//
// Audio samples go in, note strikes and verdicts come out. No UIKit or
// SwiftUI here, so the whole package builds and tests with `swift test`
// on a Mac (and on Linux, which is how it is developed in the cloud).
//
// Targets:
//   PianoEar     the engine itself (the only thing the iPad app links)
//   PianoSynth   synthetic piano tones for test fixtures
//   PianoLessons lesson format, bundled lessons, wait mode, notation layout
//   EarScoring   the fixture runner and precision/recall report
//   ear-harness  command-line front end for EarScoring
//
import PackageDescription

let package = Package(
    name: "PianoEar",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "PianoEar", targets: ["PianoEar"]),
        .library(name: "PianoSynth", targets: ["PianoSynth"]),
        .library(name: "PianoLessons", targets: ["PianoLessons"]),
        .executable(name: "ear-harness", targets: ["EarHarness"]),
    ],
    targets: [
        .target(name: "PianoEar"),
        .target(name: "PianoSynth", dependencies: ["PianoEar"]),
        // Lesson format, bundled lessons, wait-mode logic and notation layout.
        .target(name: "PianoLessons", dependencies: ["PianoEar"], resources: [.copy("Lessons"), .copy("Course")]),
        .target(name: "EarScoring", dependencies: ["PianoEar", "PianoSynth"]),
        .executableTarget(name: "EarHarness", dependencies: ["EarScoring"]),
        .testTarget(
            name: "PianoEarTests",
            dependencies: ["PianoEar", "PianoSynth", "EarScoring", "PianoLessons"]
        ),
    ]
)
