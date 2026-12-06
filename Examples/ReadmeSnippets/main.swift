// Source of truth for the README's two runnable examples. After editing,
// run `python3 scripts/readme-snippets.py --write`. The local and CI gates
// check that the published blocks match, then compile and run this target.
// Only output paths and the sunflower.md location differ in the README.
//
// Run:  swift run ReadmeSnippets [output-directory]

import Foundation
import Rostrum

let outDir = URL(filePath: CommandLine.arguments.count > 1
    ? CommandLine.arguments[1] : FileManager.default.currentDirectoryPath)

/// `#filePath`-anchored so the example runs from any working directory.
let sunflowerMD = URL(filePath: #filePath)
    .deletingLastPathComponent()                    // Examples/ReadmeSnippets
    .deletingLastPathComponent()                    // Examples
    .deletingLastPathComponent()                    // repo root
    .appending(path: "Lectern/App/Resources/Styles/sunflower.md")

// MARK: - README snippet 1: quick start

func quickStart() throws {
    let deck = try Presentation()                       // starts with one blank 16:9 slide
    let slide = try deck.slides.add(clonedFrom: deck.layout(type: "title")!)
    slide.title?.textFrame?.text = "Hello, Rostrum"
    try deck.slides.remove(at: 0)                       // drop the blank starter slide
    try deck.save(to: outDir.appending(path: "hello.pptx"))
}

// MARK: - README snippet 2: the design-authoring layer

func designAuthoring() throws {
    let deck = try Presentation()   // or open your brand template: Presentation(contentsOf: URL(filePath: "brand.potx"))
    deck.applyDesign(try Design(contentsOf: sunflowerMD))

    let arr = ChartData(categories: ["Q1", "Q2", "Q3", "Q4"],
                        series: [ChartData.Series(name: "ARR", values: [12.1, 14.6, 16.8, 18.4])])

    try deck.titleSlide("Q3 Business Review", subtitle: "Northwind", kicker: "FY26")
    try deck.bulletSlide("Highlights", ["ARR $18.4M", "Retention 91%", "NPS 47"], kicker: "Results")
    try deck.chartSlide("Revenue", .line, arr, options: ChartOptions(legend: .bottom))
    try deck.slides.remove(at: 0)   // drop the blank starter slide
    try deck.setSections([("Cover", 0), ("The Quarter", 1)])
    try deck.footer("Confidential").showSlideNumbers()
    try deck.save(to: outDir.appending(path: "review.pptx"))
}

try quickStart()
try designAuthoring()

// Reopen both to prove they are structurally valid, not just written.
for name in ["hello.pptx", "review.pptx"] {
    let url = outDir.appending(path: name)
    let reopened = try Presentation(contentsOf: url)
    if name == "review.pptx" {
        let sections = Array(reopened.sections)
        precondition(
            sections.map(\.name) == ["Cover", "The Quarter"]
                && sections.map(\.slideIndices) == [[0], [1, 2]],
            "Unexpected review.pptx sections: \(sections.map { ($0.name, $0.slideIndices) })"
        )
    }
    print("wrote and reopened \(url.path)")
}
