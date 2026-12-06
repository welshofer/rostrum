import Foundation
import Rostrum
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

func failUsage(_ message: String) -> Never {
    FileHandle.standardError.write(Data("render-regression: \(message)\n".utf8))
    exit(2)
}

let args = Array(CommandLine.arguments.dropFirst())
guard args.count <= 3 else {
    failUsage("usage: render-regression [scenario] [iterations] [output-prefix]")
}
let scenario = args.first ?? "table-banded"
let iterations: Int
if args.count > 1 {
    guard let parsed = Int(args[1]), parsed > 0 else {
        failUsage("iterations must be a positive integer, got '\(args[1])'")
    }
    iterations = parsed
} else {
    iterations = 12
}
let output: String
if args.count > 2 {
    guard !args[2].isEmpty else {
        failUsage("output prefix must not be empty")
    }
    output = args[2]
} else {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("rostrum-render-regression-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(
        at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    output = dir.appendingPathComponent("render").path
}
let frame = Rect(x: .inches(1), y: .inches(1), width: .inches(10), height: .inches(5))
let deck: Presentation
if scenario.hasPrefix("file:") {
    let path = String(scenario.dropFirst(5))
    guard !path.isEmpty else {
        failUsage("file: scenario requires a non-empty path")
    }
    deck = try Presentation(contentsOf: URL(fileURLWithPath: path))
} else {
    deck = try Presentation()
    switch scenario {
    case "table-banded", "table-grid":
        let table = try deck.slides[0].shapes.addTable(rows: 200, columns: 50, frame: frame)
        table.setContents((0..<200).map { r in (0..<50).map { "R\(r) C\($0)" } })
        if scenario == "table-grid" { table.applyBuiltInStyle(.noStyleTableGrid) }
        else { table.styleBanded(style: deck.style).cellPadding(.points(4)) }
    case "images-unique", "images-repeated":
        guard let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=") else {
            fatalError("embedded 1x1 PNG fixture invalid")
        }
        for i in 0..<250 {
            var image = png
            if scenario == "images-unique" { image.append(contentsOf: String(i).utf8) }
            try deck.slides[0].shapes.addPicture(image, frame: frame)
        }
    default:
        failUsage("unknown scenario '\(scenario)'; expected table-banded, table-grid, images-unique, images-repeated, or file:<path>")
    }
}
if let fonts = ProcessInfo.processInfo.environment["ROSTRUM_PROFILE_FONTS"] {
    for path in fonts.split(separator: "|") {
        try deck.fonts.register(Data(contentsOf: URL(fileURLWithPath: String(path))))
    }
}
let clock = ContinuousClock()
var samples: [Double] = []
for iteration in 0..<iterations {
    let start = clock.now
    let result = try deck.renderSVGReportingProblems(slideAt: 0, pixelWidth: 1200)
    let duration = start.duration(to: clock.now).components
    samples.append(Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15)
    if iteration == 0 {
        try result.svg.write(toFile: output + ".svg", atomically: true, encoding: .utf8)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(result.problems.fidelityIssues).write(to: URL(fileURLWithPath: output + "-issues.json"))
        try JSONSerialization.data(withJSONObject: ["layoutUnresolved": result.problems.layoutUnresolved, "masterUnresolved": result.problems.masterUnresolved], options: [.sortedKeys]).write(to: URL(fileURLWithPath: output + "-inheritance.json"))
    }
}
let report: [String: Any] = ["scenario": scenario, "millisecondsIncludingWarmup": samples]
FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]))
FileHandle.standardOutput.write(Data([10]))
