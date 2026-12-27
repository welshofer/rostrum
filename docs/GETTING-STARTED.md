# Getting started with Rostrum

Rostrum ships three Swift libraries in one package. Use `Rostrum` for PowerPoint
files and their editable contents; add `RostrumLayout` for template selection,
measured composition, authored-slide fitting and pagination. `LecternIR` holds
the deck-plan format the Lectern app shares with other generators; most projects
do not need it. All three work on macOS, iOS and Linux without external Swift
package dependencies.

## Install with Swift Package Manager

This complete manifest creates a command-line application. Put your Swift code
in `Sources/DeckExample/main.swift`, then run `swift run DeckExample`.

```swift
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DeckExample",
    platforms: [.macOS(.v13), .iOS(.v16)],
    dependencies: [
        .package(url: "https://github.com/welshofer/rostrum", from: "1.2.0")
    ],
    targets: [
        .executableTarget(
            name: "DeckExample",
            dependencies: [
                .product(name: "Rostrum", package: "rostrum"),
                .product(name: "RostrumLayout", package: "rostrum")
            ])
    ]
)
```

For an Xcode app, add the same repository under Package Dependencies and select
the products your target imports. `RostrumLayout` depends on `Rostrum`; it is a
separate import because document editing does not require composition.

The manifest above selects the latest release. This guide says where something is
newer than that. To use it, or anything else the
[changelog](../CHANGELOG.md#unreleased) lists as unreleased, follow development
instead:

```swift
.package(url: "https://github.com/welshofer/rostrum", branch: "main")
```

Replace `branch:` with `revision:` and a reviewed commit for a reproducible build.
Update the dependency in Xcode or run `swift package update` when deliberately
adopting a newer version, and keep the resulting `Package.resolved` with your
application.

## Create, save and reopen a deck

A new `Presentation()` contains one blank 16:9 slide. High-level builders append
slides, so remove that starter when it is not part of the intended output.
Create the output directory before saving. Reopening checks the saved package,
not only the in-memory object.

```swift
import Foundation
import Rostrum

func writeIntroduction(to outputURL: URL) throws -> Presentation {
    let deck = try Presentation()
    _ = try deck.titleSlide("Quarterly review", subtitle: "A saved, editable deck")
    let detail = try deck.bulletSlide("Progress", [
        "The document remains editable in PowerPoint.",
        "Speaker notes travel with the slide."
    ])
    try detail.setNotes("Discuss the evidence behind each result.")
    try deck.slides.remove(at: 0)
    try deck.setSections([("Overview", 0), ("Details", 1)])

    try FileManager.default.createDirectory(
        at: outputURL.deletingLastPathComponent(),
        withIntermediateDirectories: true)
    try deck.save(to: outputURL)
    let reopened = try Presentation(contentsOf: outputURL)
    precondition(reopened.slides.count == 2)
    return reopened
}

let output = URL(fileURLWithPath: "output/review.pptx")
let savedDeck = try writeIntroduction(to: output)
```

Open an existing deck with `Presentation(contentsOf:)`, make only the desired
edits, and save to a new URL to retain the original. Ordinary open/save preserves
untouched package-part payloads, including XML that the public API does not model.
The ZIP archive itself is written deterministically; its container bytes need
not match the producer's original ZIP.

## Add an editable table

New table cells center text vertically. Explicitly set `verticalAnchor` when a
particular cell needs top or bottom alignment. Existing decks keep their saved
alignment; loading an imported cell does not apply the new-authoring default.

```swift
import Foundation
import Rostrum

func writeTable(to outputURL: URL) throws {
    let deck = try Presentation()
    let slide = try deck.slides[0]
    let table = try slide.shapes.addTable(
        rows: 3, columns: 2,
        frame: Rect(x: .points(48), y: .points(72),
                    width: .points(600), height: .points(180)))
    table.setContents([
        ["Milestone", "Status"],
        ["Implementation", "Complete"],
        ["Native visual review", "Scheduled"]
    ])
    table.columnWidths([.points(380), .points(220)])
    table.rowHeights([.points(48), .points(66), .points(66)])
    let statusCell = try table.cell(1, 1)
    statusCell.verticalAnchor = .middle

    try FileManager.default.createDirectory(
        at: outputURL.deletingLastPathComponent(),
        withIntermediateDirectories: true)
    try deck.save(to: outputURL)
}
```

Rows and columns start evenly distributed within the frame. Width/height helpers
update the table extent; setting a frame does not automatically fit or paginate
its contents. `TableLayoutEngine.plan` measures an existing
table's resolved cell styles, padding and rich text without changing it. Review
`plan.fits`, cell issues and shaping diagnostics before applying its widths and
row heights. See [native table row planning](LAYOUT-ENGINE.md#native-table-row-planning).

The table API also supports row/column insertion, deletion and reordering,
merges, unmerge, padding, fills, cardinal/diagonal borders and style inspection.
Read the [cookbook](COOKBOOK.md) for individual editing operations and the
[conformance record](CONFORMANCE.md) for preview boundaries.

## Paginate a measured table

For new plain-string tables in a template, pass `TemplateTableContent` with
`.measured()` column sizing. The engine measures the whole grid, chooses widths
and splits only between complete body rows. This function requires a template
with a usable object placeholder:

```swift
import Foundation
import Rostrum
import RostrumLayout

func writeTablePages(templateURL: URL, fontURLs: [URL], outputURL: URL) throws {
    let deck = try Presentation.fromTemplate(data: Data(contentsOf: templateURL))
    _ = deck.registerEmbeddedFonts()
    for fontURL in fontURLs { _ = try deck.fonts.register(contentsOf: fontURL) }

    let rows = [["Record", "Evidence", "Status"]] + (1...30).map {
        ["R\($0)", "Original evidence for record \($0), retained in full.", "Reviewed"]
    }
    let content = TemplateTableContent(rows: rows, columnSizing: .measured())
    let engine = TemplateLayoutEngine(presentation: deck)
    let plan = try engine.planTablePages(
        title: "Evidence register", table: content,
        caption: "Source: project review records.")
    let pages = try engine.composeTablePages(plan)
    for page in pages { try page.setNotes("Discuss the underlying review evidence.") }
    try deck.setSections([("Evidence", 0)])
    try deck.validateTemplateBindings()
    try FileManager.default.createDirectory(
        at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try deck.save(to: outputURL)
    let reopened = try Presentation(contentsOf: outputURL)
    precondition(reopened.slides.count == pages.count)
}
```

Provide the exact licensed font faces named by the template. The portable library
does not discover system fonts. Missing or unsupported faces remain diagnostic
conditions; a fitting plan alone does not establish PowerPoint fidelity.

The first row, title and caption repeat on every page, and column widths remain
fixed. `plan.pages[i].bodyRows` identifies the original body-row range for notes
or provenance. Composition rechecks live fonts and styles; if geometry changed,
make a new plan. An oversized row fails instead of being clipped or split.

`TemplateTableContent.merges` supports rectangular merges with empty covered cells,
`headerRowCount` repeats several header rows, and `textDirections` rotates labels
by 90° or 270°. Rows joined by a vertical merge stay on one page. Dynamic fields
and native table autofit are outside this layout profile. The API does not paginate
arbitrary imported rich-cell XML. See [table continuations](LAYOUT-ENGINE.md#table-continuations-in-templates)
and [column constraints](LAYOUT-ENGINE.md#measured-table-column-widths).

## Compose from a PowerPoint template

`Presentation.fromTemplate(data:)` starts a new PPTX from a POTX. It removes
starter slides and their unused parts while retaining masters, layouts, themes,
slide dimensions and linked template assets. This is an explicit authoring
operation; ordinary `Presentation(contentsOf:)` preserves the original document.
Starter custom shows and sections are removed. A template resource that points to
a removed starter slide is rejected rather than left with a broken relationship.

On `main`, newer than 1.2.0: if the template was set to play a particular custom
show or slide range, the new presentation plays all slides instead. Other
slide-show settings are retained, and conflicting selections are rejected rather
than choosing one. A starter slide must also resolve to a unique part through an
unambiguous relationship ID; Rostrum checks the full slide order before clearing
its entries and presentation relationships in bulk.

```swift
import Foundation
import Rostrum
import RostrumLayout

func writeFromTemplate(
    templateURL: URL,
    outputURL: URL,
    measure: TextHeightMeasurer? = nil
) throws {
    let deck = try Presentation.fromTemplate(data: Data(contentsOf: templateURL))
    let engine = TemplateLayoutEngine(presentation: deck, measure: measure)
    let columns = [[
        LayoutParagraph("Results grounded in the source material"),
        LayoutParagraph("Supporting detail retains its outline level", level: 1)
    ]]
    let plan = try engine.plan(
        title: "Quarterly progress",
        columns: columns,
        preferredTypes: ["obj", "tx"])
    let slide = try engine.compose(plan, title: "Quarterly progress", columns: columns)
    try slide.setNotes("Explain the sources and assumptions behind this slide.")
    try deck.validateTemplateBindings()
    try FileManager.default.createDirectory(
        at: outputURL.deletingLastPathComponent(),
        withIntermediateDirectories: true)
    try deck.save(to: outputURL)
}
```

`plan` evaluates compatible placeholders and measured fit before it creates a
slide. `compose` fills the selected placeholders and records permitted local
geometry/autofit changes without rewriting the template's master or layout.
The title and columns passed to `compose` should be the content used to make the
plan. `plan.score.reasons` explains selection; `masterURI` or `layoutURI` can
restrict candidates, and `variant` chooses another ranked result.

Supply a stable `TextHeightMeasurer` for the faces and shaping rules your host
will use. Lectern supplies an Apple measurement adapter. Without one, the engine
uses explicitly registered font metrics where available and an estimate where
they are absent. A successful estimated fit is not native PowerPoint acceptance.
For explicit fit failure, choose a roomier layout, adjust the content, or use
[`MeasuredPaginator`](LAYOUT-ENGINE.md#paginate-with-the-same-fit-rule).

## Render a preview and keep its diagnostics

Font registration is explicit. Register the actual regular/bold/italic faces
required by the document before measuring or rendering. Font data registered
for preview is separate from intentionally embedding a font in the saved PPTX.
The [font guide](IMPORTING-AND-PREVIEWING.md) explains permitted embedding,
missing-face fallback and strict rendering.

```swift
import Foundation
import Rostrum

func writePreview(deckURL: URL, fontURL: URL, svgURL: URL) throws -> SlideRenderProblems {
    let deck = try Presentation(contentsOf: deckURL)
    _ = try deck.fonts.register(contentsOf: fontURL)
    let result = try deck.renderSVGReportingProblems(slideAt: 0, pixelWidth: 1280)
    try FileManager.default.createDirectory(
        at: svgURL.deletingLastPathComponent(),
        withIntermediateDirectories: true)
    try result.svg.write(to: svgURL, atomically: true, encoding: .utf8)
    return result.problems
}
```

`result.problems` separates broken inheritance and detected unsupported content
from the saved document. `fidelityIssues` carry stable codes, impacts and source
locations. Set `strictRendering: true` to throw when a known preview problem is
present. Strict success does not guarantee pixel identity with PowerPoint;
unsupported content can also survive safely in a document whose preview is
incomplete.

## Exercise the library in Lectern

The [Lectern app](../Lectern/README.md) provides template selection and a Library
Lab with 34 offline demos. Run a demo to produce its own saved PowerPoint deck,
inspect the result, and use Reveal to locate it on disk. Run All retains an
individual result for every demo; slide counts depend on the recipe. A demo's
reported support boundary and reopen checks describe what it actually exercised.

Lectern also uses measured tables in production generation and saved-content
recovery. Its result previews reopen the written file through the same pipeline
as Inspect. [Pull and rebuild Lectern](../Lectern/README.md#pull-and-rebuild) to
exercise the current library, then use the offline
[composition regression runner](../Lectern/Tools/CompositionRegression/README.md)
for fixed inputs or saved-content replay without a model call.

Use [architecture](ARCHITECTURE.md) to understand mutation boundaries,
[layout](LAYOUT-ENGINE.md) for composition details and
[conformance](CONFORMANCE.md) to plan native visual acceptance.
