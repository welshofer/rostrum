import Foundation
import LecternCore
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// Offline, deterministic content. No provider, secret or network dependency.
@main struct CompositionRegression {
    static func fixture() -> DeckIR {
        DeckIR(meta: Meta(title: "Composition acceptance"), slides: [
            IRSlide(id: "cover", layout: "title", title: "Better decisions start with clear evidence", body: Body(subtitle: "Editable native content · visual regression fixture")),
            IRSlide(id: "metrics", layout: "metrics", title: "Three measures explain the change", body: Body(stats: [.init(value: "31%", label: "First group"), .init(value: "17%", label: "Second group"), .init(value: "14 pts", label: "Difference")], source: "Synthetic regression data; not a factual claim.")),
            IRSlide(id: "timeline", layout: "timeline", title: "Move from evidence to a decision", body: Body(milestones: [.init(label: "Observe", detail: "Collect the facts"), .init(label: "Compare", detail: "Evaluate alternatives"), .init(label: "Decide", detail: "Choose a next step")])),
            IRSlide(id: "process", layout: "diagram", title: "A repeatable process", body: Body(diagram: .init(kind: "process", items: ["Collect", "Evaluate", "Act"]))),
            IRSlide(id: "cycle", layout: "diagram", title: "Learning feeds the next decision", body: Body(diagram: .init(kind: "cycle", items: ["Observe", "Test", "Measure", "Learn"]))),
            IRSlide(id: "pyramid", layout: "diagram", title: "Build on a sound foundation", body: Body(diagram: .init(kind: "pyramid", items: ["Decision", "Analysis", "Evidence"]))),
            IRSlide(id: "quadrant", layout: "quadrant", title: "Consider impact and effort", body: Body(quadrants: [.init(heading: "Quick wins", detail: "High impact, low effort"), .init(heading: "Invest", detail: "High impact, high effort"), .init(heading: "Maintain", detail: "Low impact, low effort"), .init(heading: "Reconsider", detail: "Low impact, high effort")], xAxis: "Effort increases →", yAxis: "Impact increases ↑")),
            IRSlide(id: "bands", layout: "bands", title: "Three priorities", body: Body(items: ["Preserve the evidence", "Make the choice clear", "Agree on the next action"])),
            IRSlide(id: "chart", layout: "chart", title: "Compare groups using a common scale", body: Body(chart: .init(kind: "bar", categories: ["Group A", "Group B", "Group C"], series: [.init(name: "Share (%)", values: [31, 17, 25])]), source: "Synthetic regression data; the labels and values must remain editable.")),
            IRSlide(id: "table", layout: "table", title: "Definitions need room to breathe", body: Body(table: .init(headers: ["Term", "Meaning", "Example"], rows: [["Anomaly", "Difference from a baseline", "Temperature above reference"], ["Adaptation", "Reduce harm from impacts", "Heat-health action plans"], ["Net zero", "Emissions balanced by removals", "Balance residual emissions"]]), source: "Regression vocabulary; inspect wrapped rows and source clearance.")),
            IRSlide(id: "comparison", layout: "comparison", title: "Keep the alternatives distinct", body: Body(left: .init(heading: "First approach", bullets: ["A short statement", "A second supporting fact"]), right: .init(heading: "Second approach", bullets: ["Another statement", "A different supporting fact"]))),
            IRSlide(id: "image-fit", layout: "bullets", title: "Preserve every part of an explanatory image", body: Body(bullets: [.init(text: "Check all four corner labels."), .init(text: "Keep the original image aspect ratio.")]), image: ImageBrief(prompt: "Edge-label calibration diagram", aspect: "16:9")),
            IRSlide(id: "closing", layout: "closing", title: "Choose the next action", body: Body(callToAction: "Name an owner and a date."))
        ])
    }
    /// Runs the real new-deck path without model calls or an API key.
    static func tableFixture() -> DeckIR {
        let rows = (1...28).map { ["R\($0)", "Observation \($0) preserves every original word and needs room to wrap naturally.", "1,234"] }
        let source = (1...60).map { "Source \($0) preserves its evidence and publication details." }.joined(separator: "\n")
        return DeckIR(meta: Meta(title: "Lectern measured tables"),
            sections: [.init(id: "evidence", title: "Evidence", slideIds: ["cover", "table", "sources"])], slides: [
                IRSlide(id: "cover", layout: "title", title: "Evidence with room to read",
                    body: Body(subtitle: "Editable tables, repeated headers and preserved sources")),
                IRSlide(id: "table", layout: "table", title: "Every record remains editable",
                    body: Body(table: .init(headers: ["ID", "Observation", "Value"], rows: rows),
                        source: "Synthetic regression records; retain all 28 rows."), notes: "Keep these speaker notes on every table page."),
                IRSlide(id: "sources", layout: "table", title: "Long sources stay with their evidence",
                    body: Body(table: .init(headers: ["Record", "Value"], rows: [["First", "12.5"], ["Second", "38.0"]]), source: source),
                    notes: "Full source details follow the native table.")])
    }
    static func main() async {
        do { try await run() }
        catch {
            FileHandle.standardError.write(Data("Composition regression failed: \(error)\n".utf8))
            exit(1)
        }
    }
    enum Failure: Error, CustomStringConvertible {
        case usage(String)
        var description: String { switch self { case .usage(let message): return message } }
    }
    static func run() async throws {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let output = args.first, !output.isEmpty, !output.hasPrefix("-") else {
            throw Failure.usage("Usage: CompositionRegression OUTPUT [template.potx | design.md ...] [--tables | --layouts | --replay deck.json]")
        }
        var deck = fixture()
        var useDefaultImages = true
        var images: [String: Data] = [:]
        var styles: [String] = []
        var i = 1
        while i < args.count {
            let arg = args[i]
            if arg == "--tables" {
                deck = tableFixture(); useDefaultImages = false; images = [:]; i += 1
            } else if arg == "--layouts" {
                deck = LibraryLab.generatedLayoutExample(); useDefaultImages = false; images = [:]; i += 1
            } else if arg == "--replay" {
                guard i + 1 < args.count else { throw Failure.usage("--replay requires a saved-content file") }
                let replayPath = args[i + 1]
                let data = try Data(contentsOf: URL(fileURLWithPath: replayPath))
                let decoder = JSONDecoder()
                do {
                    let snapshot = try decoder.decode(RenderSnapshot.self, from: data)
                    deck = snapshot.deck; images = snapshot.images; useDefaultImages = false
                } catch let snapshotError {
                    do {
                        deck = try decoder.decode(DeckIR.self, from: data)
                        images = [:]; useDefaultImages = false
                    } catch let deckError {
                        throw Failure.usage("Could not decode --replay file '\(replayPath)' as RenderSnapshot (\(snapshotError)) or DeckIR (\(deckError))")
                    }
                }
                i += 2
            } else if arg.hasPrefix("--") || arg.hasPrefix("-") {
                throw Failure.usage("Unknown option: \(arg)\nUsage: CompositionRegression OUTPUT [template.potx | design.md ...] [--tables | --layouts | --replay deck.json]")
            } else {
                styles.append(arg); i += 1
            }
        }
        if useDefaultImages {
            guard let imageURL = Bundle.module.url(forResource: "image-fit", withExtension: "png", subdirectory: "Resources") else {
                throw Failure.usage("Missing bundled regression fixture resource: Resources/image-fit.png")
            }
            images = ["image-fit": try Data(contentsOf: imageURL)]
        }
        let root = URL(fileURLWithPath: output)
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: root.path, isDirectory: &isDir) {
            guard isDir.boolValue else {
                throw Failure.usage("Output path exists and is not a directory: \(root.path)")
            }
            let existing = try fm.contentsOfDirectory(atPath: root.path)
            guard existing.isEmpty else {
                throw Failure.usage("Refusing to overwrite non-empty output directory: \(root.path)")
            }
        }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        if styles.isEmpty { styles = [""] }
        var records: [[String: Any]] = []
        var profiles: [[String: Any]] = []
        let clock = ContinuousClock()
        for (n, path) in styles.enumerated() {
            let file = URL(fileURLWithPath: path)
            let isTemplate = file.pathExtension.lowercased() == "potx"
            let directory = root.appendingPathComponent("\(n + 1)-" + (path.isEmpty ? "default" : file.deletingPathExtension().lastPathComponent))
            let start = clock.now
            do {
                let template = isTemplate ? try PowerPointTemplate(data: Data(contentsOf: file), name: file.lastPathComponent) : nil
                let trace = PipelineTrace()
                let result = try await PipelineTrace.$current.withValue(trace) {
                    try await DeckRenderer().render(deck, designURL: isTemplate || path.isEmpty ? nil : file,
                        notesEnabled: true, into: directory, images: images, template: template)
                }
                let elapsed = start.duration(to: clock.now).components
                let renderSeconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
                profiles.append(["style": path, "stages": try JSONSerialization.jsonObject(with: JSONEncoder().encode(trace.report))])
                for (index, svg) in result.previews.enumerated() {
                    try svg.write(to: directory.appendingPathComponent("slide-\(index + 1).svg"), atomically: true, encoding: .utf8)
                }
                let previewEvidence: [[String: Any]] = result.previewDiagnostics.map { diagnostic in
                    ["slideNumber": diagnostic.slideNumber, "failure": diagnostic.failure as Any? ?? NSNull(),
                     "layoutUnresolved": diagnostic.layoutUnresolved, "masterUnresolved": diagnostic.masterUnresolved,
                     "messages": diagnostic.messages, "issues": diagnostic.issues.map {
                        ["code": $0.code, "impact": $0.impact, "message": $0.message, "partURI": $0.partURI,
                         "shapeID": $0.shapeID as Any? ?? NSNull(), "path": $0.path]
                     }]
                }
                try JSONSerialization.data(withJSONObject: previewEvidence, options: [.prettyPrinted, .sortedKeys])
                    .write(to: directory.appendingPathComponent("preview-diagnostics.json"))
                let snapshot = RenderSnapshot(deck: deck, images: images, design: isTemplate || path.isEmpty ? nil : try String(contentsOf: file, encoding: .utf8), template: template)
                let saved = try snapshot.save(in: directory)
                let content = try RenderContentCheck.inspect(result.url, expected: deck)
                let contentRecord = try JSONSerialization.jsonObject(with: JSONEncoder().encode(content))
                let accepted = result.schemaIssues.isEmpty && result.droppedContent.isEmpty && content.issues.isEmpty
                records.append(["deck": result.url.path, "snapshot": saved.path, "slides": result.slideCount,
                    "renderSeconds": renderSeconds, "schemaIssues": result.schemaIssues,
                    "warnings": result.warnings, "missingFonts": result.unmeasuredFonts,
                    "droppedContent": result.droppedContent, "contentCheck": contentRecord,
                    "structuralStatus": accepted ? "passed" : "failed",
                    "visualStatus": "needs-powerpoint-review"])
                print("\(accepted ? "Wrote" : "CHECK FAILED for") \(result.slideCount) slides: \(result.url.path)")
            } catch {
                records.append(["style": path, "error": String(describing: error), "visualStatus": "render-failed"])
                print("FAILED \(path): \(error)")
            }
        }
        try JSONSerialization.data(withJSONObject: profiles, options: [.prettyPrinted, .sortedKeys])
            .write(to: root.appendingPathComponent("timings.json"))
        let data = try JSONSerialization.data(withJSONObject: records, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: root.appendingPathComponent("manifest.json"))
        if records.contains(where: { $0["error"] != nil || $0["structuralStatus"] as? String == "failed" }) {
            throw Failure.usage("One or more styles failed rendering or content checks; see manifest.json")
        }
    }
}
