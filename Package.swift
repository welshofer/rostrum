// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Rostrum",
    platforms: [
        .macOS(.v13),
        .iOS(.v16),
    ],
    products: [
        .library(name: "Rostrum", targets: ["Rostrum"]),
        .library(name: "RostrumLayout", targets: ["RostrumLayout"]),
        // The lectern.deck/1 Deck IR alone (Foundation only): one definition for
        // every renderer — LecternCore (.pptx) and DeckMonkey (.key).
        .library(name: "LecternIR", targets: ["LecternIR"]),
    ],
    targets: [
        .target(name: "Rostrum"),
        .target(name: "RostrumLayout", dependencies: ["Rostrum"]),
        .target(name: "LecternIR"),
        .testTarget(name: "LecternIRTests", dependencies: ["LecternIR"]),
        .testTarget(name: "RostrumLayoutTests", dependencies: ["RostrumLayout", "Rostrum"]),
        .executableTarget(
            name: "ClimateDeck",
            dependencies: ["Rostrum"],
            path: "Examples/ClimateDeck"),
        .executableTarget(
            name: "FlexDeck",
            dependencies: ["Rostrum"],
            path: "Examples/FlexDeck"),
        .executableTarget(
            name: "SunflowerDeck",
            dependencies: ["Rostrum"],
            path: "Examples/SunflowerDeck"),
        .executableTarget(
            name: "ReadmeSnippets",
            dependencies: ["Rostrum"],
            path: "Examples/ReadmeSnippets"),
        .executableTarget(
            name: "rostrum-gen",
            path: "Tools/rostrum-gen"),
        .executableTarget(
            name: "design-audit",
            dependencies: ["Rostrum"],
            path: "Tools/design-audit"),
        .executableTarget(
            name: "rostrum-benchmark",
            dependencies: ["Rostrum"],
            path: "Tools/rostrum-benchmark"),
        .executableTarget(
            name: "native-fidelity",
            dependencies: ["Rostrum", "RostrumLayout"],
            path: "Tools/native-fidelity",
            exclude: ["README.md", "run.py", "test_pack.py"]),
        .executableTarget(
            name: "pptx-tool",
            dependencies: ["Rostrum"],
            path: "Tools/pptx-tool"),
        .executableTarget(
            name: "rostrum-bench",
            dependencies: ["Rostrum"],
            path: "Tools/rostrum-bench",
            exclude: ["run.py", "corpus.json"]),
        .testTarget(
            name: "RostrumTests",
            dependencies: ["Rostrum"],
            resources: [.copy("Fixtures")]),
    ]
)

// ROSTRUM_RELEASE_CHECKS=1 swift test -c release
//
// Reruns, optimized, the text and table tests that Debug already passed.
// RostrumLayoutTests and LecternIRTests run in full. RostrumTests is limited to
// the files below, and the executables are left out, because optimizing the rest
// takes minutes and these tests take seconds. Every test in a listed file runs.
// ReleaseCheckListTests fails if a listed file is moved or renamed.
if Context.environment["ROSTRUM_RELEASE_CHECKS"] == "1" {
    package.targets.removeAll { $0.type == .executable }
    package.targets.first { $0.name == "RostrumTests" }?.sources = [
        "ChartPreviewFidelityTests.swift",
        "FontFaceTests.swift",     // builds fonts for PreparedRichTextTests
        "FontMetricsTests.swift",  // builds fonts for FontFaceTests
        "MeasuredChartLayoutTests.swift",
        "NativeGlyphPlacementTests.swift",
        "ParagraphJustificationTests.swift",
        "PreparedRichTextTests.swift",
        "PreviewSymbolTests.swift",
        "TabLayoutTests.swift",
        "TextShaperTests.swift",
    ]
}
