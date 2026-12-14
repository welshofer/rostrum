import Foundation
import Rostrum

/// The SVG renderer and cell fitText use a horizontal text box with the cell's
/// dimensions swapped. Insets remain in that text coordinate system. Search
/// its inline extent (the physical row height), keeping full-size text and the
/// physical column width fixed. Every accepted extent has actually been laid out;
/// mixed run sizes need not have a globally monotonic wrapping-height function.
struct RotatedTableCellMeasurement {
    let height: EMU
    let occupiedWidth: EMU
    let issues: [TableLayoutIssue]
    let diagnostics: [ShapingDiagnostic]

    static func layout(_ input: TableCellInput, width: EMU, height: EMU,
                       fonts: FontLibrary, theme: Theme) -> RichTextLayout {
        RichTextLayout(textBody: input.body, width: height.points, height: width.points,
            fonts: fonts, theme: theme, inheritedStyles: [input.style], maxLines: 65,
            insets: input.insets, verticalAnchor: "t", context: .tableCell, preparation: input.preparation)
    }

    static func issues(_ geometry: RichTextLayout, input: TableCellInput,
                       width: EMU, height: EMU) -> [TableLayoutIssue] {
        var result: [TableLayoutIssue] = []
        if geometry.truncated || geometry.lines.count > 64 { result.append(.lineLimit) }
        if geometry.usedEmergencyLineBreak { result.append(.wordSplit) }
        let blockAvailable = width.points - input.insets.top - input.insets.bottom
        if !(blockAvailable > 0) || !geometry.contentHeight.isFinite
            || geometry.contentHeight > blockAvailable + 0.01 {
            result.append(.horizontalOverflow)
        }
        let inlineAvailable = height.points - input.insets.left - input.insets.right
        if !(inlineAvailable > 0) || geometry.overflowsWidth {
            result.append(.heightLimit)
        }
        return result
    }

    private static func maxHorizontalIndentPt(in body: XML.Element) -> Double {
        var extra = 0.0
        for node in body.children {
            guard case .element(let p) = node, p.name == "a:p",
                  let pPr = p.firstChild(named: "a:pPr") else { continue }
            let marL = max(0, pPr.coordinate("marL") ?? 0)
            let marR = max(0, pPr.coordinate("marR") ?? 0)
            let indent = pPr.coordinate("indent") ?? 0
            let firstLine = Double(marL) + Double(indent)
            let worstEMU = max(Double(marL), firstLine) + Double(marR)
            let pt = worstEMU / Double(EMU.perPoint)
            if pt.isFinite, pt > extra { extra = pt }
        }
        return extra
    }

    init(input: TableCellInput, width: EMU, fonts: FontLibrary, theme: Theme,
         fragments: RichTextLayout.FragmentMeasurements? = nil) {
        let limit = EMU.points(1_000_000)
        var input = input
        // One immutable preparation (with shared fragment shaping cache) serves
        // all local height trials, including the baseline width candidate and
        // callers without a column search.
        if input.preparation == nil { input.preparation = .init(fragments: fragments ?? .init()) }
        var upper = limit
        var accepted = Self.layout(input, width: width, height: upper, fonts: fonts, theme: theme)
        let initialIssues = Self.issues(accepted, input: input, width: width, height: upper)
        if !initialIssues.isEmpty {
            let requiredWidth = accepted.contentHeight + input.insets.top + input.insets.bottom
            let reportedWidth: EMU
            if requiredWidth.isFinite, requiredWidth > 0 {
                reportedWidth = .points(min(limit.points, ceil(requiredWidth)))
            } else {
                reportedWidth = width
            }
            height = .zero
            occupiedWidth = max(width, reportedWidth)
            issues = initialIssues
            diagnostics = accepted.diagnostics
            return
        }
        // Start near the unwrapped advance plus any paragraph marL/marR/indent.
        // Tabs can require more than this estimate; in that case retain the
        // verified bounded upper extent.
        let maxLineWidth = accepted.lines.map(\.width).max() ?? 0
        let insetSpan = input.insets.left + input.insets.right
        let estimate = maxLineWidth + Self.maxHorizontalIndentPt(in: input.body) + insetSpan + 1
        let guessed = EMU.points(min(limit.points, max(0.125, ceil(estimate * 8) / 8)))
        let probe = Self.layout(input, width: width, height: guessed, fonts: fonts, theme: theme)
        let probeSucceeded = Self.issues(probe, input: input, width: width, height: guessed).isEmpty
        if probeSucceeded {
            upper = guessed; accepted = probe
        }
        var upperTicks = Int(ceil(upper.points * 8))
        let insetFloor = max(0, Int(floor(insetSpan * 8)))
        var lower = min(insetFloor, max(0, upperTicks - 1))
        if probeSucceeded, input.body.firstChild(named: "a:bodyPr")?[attribute: "wrap"] == "none" {
            let tightTicks = max(lower + 1, Int(floor((maxLineWidth + insetSpan) * 8)) - 1)
            if tightTicks < upperTicks {
                let tightTrial = EMU.points(Double(tightTicks) / 8)
                let tightGeometry = Self.layout(input, width: width, height: tightTrial, fonts: fonts, theme: theme)
                if Self.issues(tightGeometry, input: input, width: width, height: tightTrial).isEmpty {
                    upperTicks = tightTicks; upper = tightTrial; accepted = tightGeometry
                } else {
                    lower = max(lower, tightTicks)
                }
            }
        }
        // Bounded search on the native eighth-point capacity grid. At most 23
        // layouts per style/width, including the probes above. This is a
        // verified fit, not a global minimum or PowerPoint's native autofit.
        for _ in 0..<20 {
            guard upperTicks - lower > 1 else { break }
            let middle = lower + (upperTicks - lower) / 2
            let trial = EMU.points(Double(middle) / 8)
            let geometry = Self.layout(input, width: width, height: trial, fonts: fonts, theme: theme)
            if Self.issues(geometry, input: input, width: width, height: trial).isEmpty {
                upperTicks = middle; upper = trial; accepted = geometry
            } else { lower = middle }
        }
        height = upper
        occupiedWidth = .points(ceil(accepted.contentHeight + input.insets.top + input.insets.bottom))
        issues = []; diagnostics = accepted.diagnostics
    }
}
