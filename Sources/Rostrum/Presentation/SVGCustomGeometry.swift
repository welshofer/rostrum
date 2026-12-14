import Foundation

/// Read-only DrawingML paths. Coordinates are resolved before emission so a
/// path's private coordinate system cannot scale the shape's stroke width.
enum SVGCustomGeometry {
    struct Path {
        let data: String
        let fill: Bool
        let stroke: Bool
        let closed: Bool
        /// DrawingML path shading: an overlay opacity, negative for black
        /// (`darken`, `darkenLess`) and positive for white (`lighten`,
        /// `lightenLess`). ECMA-376 names the modes without fixing amounts;
        /// 40% and 20% are this preview's approximation.
        var shade: Double = 0
    }

    private static let shades: [String: Double] = [
        "norm": 0, "none": 0, "darken": -0.4, "darkenLess": -0.2, "lighten": 0.4, "lightenLess": 0.2,
    ]

    struct Resolved {
        var paths: [Path]
        /// The geometry's `a:rect` text rectangle in shape-local units, when
        /// it has one and every edge resolves.
        var textRect: (left: Double, top: Double, right: Double, bottom: Double)?
    }

    static func supportsArrowheads(_ geometry: XML.Element) -> Bool {
        guard let list = geometry.firstChild(named: "a:pathLst"), !list.childElements.isEmpty else { return false }
        let stroked = list.childElements.filter {
            $0.name == "a:path" && !["0", "false"].contains($0[attribute: "stroke"] ?? "1")
        }
        guard !stroked.isEmpty else { return false }
        return stroked.allSatisfy { path in
            !path.childElements.isEmpty && !path.childElements.contains { $0.name == "a:close" }
        }
    }

    static func paths(_ geometry: XML.Element, width: Double, height: Double) -> [Path]? {
        resolve(geometry, width: width, height: height)?.paths
    }

    private static let guideLimit = 1e60

    private struct GuideScope {
        let width: Double
        let height: Double
        let shortSide: Double
        let longSide: Double
        /// Authored `a:avLst` / `a:gdLst` values only. `Double.nan` acts as a
        /// tombstone so a failed guide that shadows a built-in name does not
        /// fall through to the built-in value.
        var authored: [String: Double] = [:]

        init(width: Double, height: Double) {
            self.width = width
            self.height = height
            self.shortSide = min(width, height)
            self.longSide = max(width, height)
        }

        private func builtin(_ token: Substring) -> Double? {
            switch token {
            case "w", "r": return width
            case "h", "b": return height
            case "l", "t": return 0
            case "hc": return width / 2
            case "vc": return height / 2
            case "ss": return shortSide
            case "ls": return longSide
            case "cd2": return 10_800_000
            case "cd4": return 5_400_000
            case "cd8": return 2_700_000
            case "3cd4": return 16_200_000
            case "3cd8": return 8_100_000
            case "5cd8": return 13_500_000
            case "7cd8": return 18_900_000
            case "wd2": return width / 2
            case "wd3": return width / 3
            case "wd4": return width / 4
            case "wd5": return width / 5
            case "wd6": return width / 6
            case "wd8": return width / 8
            case "wd10": return width / 10
            case "wd12": return width / 12
            case "wd16": return width / 16
            case "wd32": return width / 32
            case "hd2": return height / 2
            case "hd3": return height / 3
            case "hd4": return height / 4
            case "hd5": return height / 5
            case "hd6": return height / 6
            case "hd8": return height / 8
            case "hd10": return height / 10
            case "hd12": return height / 12
            case "hd16": return height / 16
            case "hd32": return height / 32
            case "ssd2": return shortSide / 2
            case "ssd3": return shortSide / 3
            case "ssd4": return shortSide / 4
            case "ssd5": return shortSide / 5
            case "ssd6": return shortSide / 6
            case "ssd8": return shortSide / 8
            case "ssd10": return shortSide / 10
            case "ssd12": return shortSide / 12
            case "ssd16": return shortSide / 16
            case "ssd32": return shortSide / 32
            default: return nil
            }
        }

        func value(_ token: Substring) -> Double? {
            if !authored.isEmpty, let hit = authored[String(token)] {
                return hit.isFinite && abs(hit) <= SVGCustomGeometry.guideLimit ? hit : nil
            }
            if let number = builtin(token) ?? Double(token),
               number.isFinite, abs(number) <= SVGCustomGeometry.guideLimit {
                return number
            }
            return nil
        }

        func value(_ token: String?) -> Double? {
            guard let token else { return nil }
            if !authored.isEmpty, let hit = authored[token] {
                return hit.isFinite && abs(hit) <= SVGCustomGeometry.guideLimit ? hit : nil
            }
            if let number = builtin(token[...]) ?? Double(token),
               number.isFinite, abs(number) <= SVGCustomGeometry.guideLimit {
                return number
            }
            return nil
        }

        mutating func evaluateList(_ list: XML.Element?) -> Bool {
            guard let list else { return true }
            var guideCount = 0
            for node in list.children {
                guard case .element(let guide) = node else { continue }
                guideCount += 1
                guard guideCount <= 4096 else { return false }
                guard let name = guide[attribute: "name"], let formula = guide[attribute: "fmla"] else { continue }
                // Scan op and up to 3 argument tokens without allocating [String] or [Double].
                var idx = formula.startIndex
                let end = formula.endIndex
                func nextToken() -> Substring? {
                    while idx < end && formula[idx].isWhitespace { formula.formIndex(after: &idx) }
                    guard idx < end else { return nil }
                    let start = idx
                    while idx < end && !formula[idx].isWhitespace { formula.formIndex(after: &idx) }
                    return formula[start..<idx]
                }
                guard let op = nextToken() else { continue }
                let t0 = nextToken()
                let t1 = t0 != nil ? nextToken() : nil
                let t2 = t1 != nil ? nextToken() : nil
                let t3 = t2 != nil ? nextToken() : nil
                guard t3 == nil else { authored[name] = .nan; continue }
                let a0: Double? = t0.flatMap { value($0) }
                let a1: Double? = t1.flatMap { value($0) }
                let a2: Double? = t2.flatMap { value($0) }
                let argCount: Int
                if t0 == nil {
                    argCount = 0
                } else if t1 == nil {
                    guard a0 != nil else { authored[name] = .nan; continue }
                    argCount = 1
                } else if t2 == nil {
                    guard a0 != nil, a1 != nil else { authored[name] = .nan; continue }
                    argCount = 2
                } else {
                    guard a0 != nil, a1 != nil, a2 != nil else { authored[name] = .nan; continue }
                    argCount = 3
                }
                let result: Double?
                switch (op, argCount) {
                case ("val", 1): result = a0!
                case ("*/", 3): result = a2! == 0 ? nil : a0! * a1! / a2!
                case ("+-", 3): result = a0! + a1! - a2!
                case ("+/", 3): result = a2! == 0 ? nil : (a0! + a1!) / a2!
                case ("?:", 3): result = a0! > 0 ? a1! : a2!
                case ("abs", 1): result = abs(a0!)
                case ("min", 2): result = min(a0!, a1!)
                case ("max", 2): result = max(a0!, a1!)
                case ("sqrt", 1): result = a0! >= 0 ? sqrt(a0!) : nil
                case ("pin", 3): result = max(a0!, min(a1!, a2!))
                case ("mod", 3): result = hypot(hypot(a0!, a1!), a2!)
                case ("sin", 2): result = a0! * sin(a1! * .pi / 10_800_000)
                case ("cos", 2): result = a0! * cos(a1! * .pi / 10_800_000)
                case ("tan", 2): result = a0! * tan(a1! * .pi / 10_800_000)
                case ("at2", 2): result = atan2(a1!, a0!) * 10_800_000 / .pi
                case ("cat2", 3): result = a0! * cos(atan2(a2!, a1!))
                case ("sat2", 3): result = a0! * sin(atan2(a2!, a1!))
                default: result = nil
                }
                if let r = result, r.isFinite, abs(r) <= SVGCustomGeometry.guideLimit {
                    authored[name] = r
                } else {
                    authored[name] = .nan
                }
            }
            return true
        }
    }

    private static func evaluateGuides(_ geometry: XML.Element, width: Double, height: Double) -> GuideScope? {
        // Guides hold intermediate products (the circular-arrow presets square
        // EMU lengths twice), so they get far more headroom than the 1e14
        // bound that emitted coordinates and radii must still satisfy.
        // Unsupported, unused connection-site guides do not invalidate paths.
        // A path that references one fails explicitly rather than inventing 0.
        var scope = GuideScope(width: width, height: height)
        guard scope.evaluateList(geometry.firstChild(named: "a:avLst")),
              scope.evaluateList(geometry.firstChild(named: "a:gdLst")) else { return nil }
        return scope
    }

    private static func resolveTextRect(_ geometry: XML.Element, scope: GuideScope) -> (left: Double, top: Double, right: Double, bottom: Double)? {
        guard let rect = geometry.firstChild(named: "a:rect"),
              let left = scope.value(rect[attribute: "l"]), let top = scope.value(rect[attribute: "t"]),
              let right = scope.value(rect[attribute: "r"]), let bottom = scope.value(rect[attribute: "b"]),
              left.isFinite, top.isFinite, right.isFinite, bottom.isFinite,
              abs(left) <= 1e14, abs(top) <= 1e14, abs(right) <= 1e14, abs(bottom) <= 1e14,
              right >= left, bottom >= top,
              right - left <= 1e14, bottom - top <= 1e14 else { return nil }
        return (left, top, right, bottom)
    }

    /// Evaluates `a:avLst`, `a:gdLst`, and `a:rect` without formatting `a:pathLst`
    /// commands, used by `SVGPresetGeometry.textFrame` for generated presets.
    static func textRect(_ geometry: XML.Element, width: Double, height: Double) -> (left: Double, top: Double, right: Double, bottom: Double)? {
        guard width >= 0, height >= 0, width.isFinite, height.isFinite,
              geometry.firstChild(named: "a:rect") != nil,
              let list = geometry.firstChild(named: "a:pathLst") else { return nil }
        var pathCount = 0
        for node in list.children {
            if case .element = node {
                pathCount += 1
                if pathCount > 4096 { return nil }
            }
        }
        guard pathCount > 0, let scope = evaluateGuides(geometry, width: width, height: height) else { return nil }
        return resolveTextRect(geometry, scope: scope)
    }

    static func resolve(_ geometry: XML.Element, width: Double, height: Double) -> Resolved? {
        guard width >= 0, height >= 0, width.isFinite, height.isFinite,
              let list = geometry.firstChild(named: "a:pathLst") else { return nil }
        var pathCount = 0
        for node in list.children {
            if case .element = node {
                pathCount += 1
                if pathCount > 4096 { return nil }
            }
        }
        guard pathCount > 0, let scope = evaluateGuides(geometry, width: width, height: height) else { return nil }
        var result: [Path] = [], commands = 0
        result.reserveCapacity(pathCount)
        for pathNode in list.children {
            guard case .element(let path) = pathNode else { continue }
            guard path.name == "a:path", let shade = shades[path[attribute: "fill"] ?? "norm"] else { return nil }
            let explicitW: Double?
            if let rawW = path[attribute: "w"] {
                guard let parsed = Double(rawW), parsed.isFinite, parsed > 0 else { return nil }
                explicitW = parsed
            } else {
                explicitW = nil
            }
            let explicitH: Double?
            if let rawH = path[attribute: "h"] {
                guard let parsed = Double(rawH), parsed.isFinite, parsed > 0 else { return nil }
                explicitH = parsed
            } else {
                explicitH = nil
            }
            guard explicitW != nil || explicitH != nil || width > 0 || height > 0 else { return nil }
            let sx = explicitW.map { width / $0 } ?? 1.0
            let sy = explicitH.map { height / $0 } ?? 1.0
            guard sx.isFinite, sy.isFinite else { return nil }
            var parts: [String] = [], hasPoint = false, hasClose = false
            parts.reserveCapacity(path.children.count)
            var currentX = 0.0, currentY = 0.0, startX = 0.0, startY = 0.0
            for cmdNode in path.children {
                guard case .element(let command) = cmdNode else { continue }
                commands += 1
                guard commands <= 65536 else { return nil }
                if command.name == "a:close" {
                    guard hasPoint else { return nil }
                    parts.append("Z")
                    hasClose = true
                    currentX = startX
                    currentY = startY
                    continue
                }
                if command.name == "a:arcTo" {
                    var hasChildElement = false
                    for c in command.children { if case .element = c { hasChildElement = true; break } }
                    guard hasPoint, !hasChildElement,
                          let wR = scope.value(command[attribute: "wR"]),
                          let hR = scope.value(command[attribute: "hR"]),
                          let stAng = scope.value(command[attribute: "stAng"]),
                          let swAng = scope.value(command[attribute: "swAng"]),
                          wR > 0, hR > 0, abs(swAng) <= 21_600_000 else { return nil }
                    let rx = wR * sx, ry = hR * sy
                    guard rx.isFinite, ry.isFinite, rx > 0, ry > 0,
                          abs(rx) <= 1e14, abs(ry) <= 1e14 else { return nil }
                    if swAng == 0 {
                        parts.append("L" + SVGNumber.decimal(currentX * sx) + " " + SVGNumber.decimal(currentY * sy))
                        continue
                    }
                    func unitTrig(_ angle: Double) -> (sin: Double, cos: Double) {
                        let rad = angle * .pi / 10_800_000
                        let s = sin(rad), c = cos(rad)
                        return (abs(s) < 1e-12 ? 0 : s, abs(c) < 1e-12 ? 0 : c)
                    }
                    let startTrig = unitTrig(stAng)
                    let startPhi = atan2(startTrig.sin / hR, startTrig.cos / wR)
                    let cx = currentX - wR * cos(startPhi)
                    let cy = currentY - hR * sin(startPhi)
                    let steps = max(1, min(4, Int(ceil(abs(swAng) / 5_400_000))))
                    let stepSw = swAng / Double(steps)
                    let sweepFlag = stepSw >= 0 ? 1 : 0
                    for step in 1...steps {
                        let stepTrig = unitTrig(stAng + stepSw * Double(step))
                        let phi = atan2(stepTrig.sin / hR, stepTrig.cos / wR)
                        let rawEndX = cx + wR * cos(phi)
                        let rawEndY = cy + hR * sin(phi)
                        let endX = abs(rawEndX - rawEndX.rounded()) < 1e-9 ? rawEndX.rounded() : rawEndX
                        let endY = abs(rawEndY - rawEndY.rounded()) < 1e-9 ? rawEndY.rounded() : rawEndY
                        let rawScaledX = endX * sx, rawScaledY = endY * sy
                        let scaledX = abs(rawScaledX - rawScaledX.rounded()) < 1e-9 ? rawScaledX.rounded() : rawScaledX
                        let scaledY = abs(rawScaledY - rawScaledY.rounded()) < 1e-9 ? rawScaledY.rounded() : rawScaledY
                        guard scaledX.isFinite, scaledY.isFinite,
                              abs(scaledX) <= 1e14, abs(scaledY) <= 1e14 else { return nil }
                        parts.append("A" + SVGNumber.decimal(rx) + " " + SVGNumber.decimal(ry)
                            + " 0 0 \(sweepFlag) " + SVGNumber.decimal(scaledX) + " " + SVGNumber.decimal(scaledY))
                        currentX = endX
                        currentY = endY
                    }
                    continue
                }
                let count: Int, letter: String
                switch command.name {
                case "a:moveTo": count = 1; letter = "M"
                case "a:lnTo": count = 1; letter = "L"
                case "a:quadBezTo": count = 2; letter = "Q"
                case "a:cubicBezTo": count = 3; letter = "C"
                default: return nil
                }
                guard command.name == "a:moveTo" || hasPoint else { return nil }
                var ptCount = 0
                var segment = letter
                for ptNode in command.children {
                    guard case .element(let point) = ptNode, point.name == "a:pt" else { continue }
                    ptCount += 1
                    guard ptCount <= count else { return nil }
                    guard let x = scope.value(point[attribute: "x"]), let y = scope.value(point[attribute: "y"]),
                          (x * sx).isFinite, (y * sy).isFinite,
                          abs(x * sx) <= 1e14, abs(y * sy) <= 1e14 else { return nil }
                    if ptCount > 1 { segment += " " }
                    segment += SVGNumber.decimal(x * sx) + " " + SVGNumber.decimal(y * sy)
                    currentX = x
                    currentY = y
                    if command.name == "a:moveTo" {
                        startX = x
                        startY = y
                    }
                }
                guard ptCount == count else { return nil }
                parts.append(segment); hasPoint = true
            }
            guard hasPoint else { return nil }
            result.append(Path(data: parts.joined(separator: " "), fill: path[attribute: "fill"] != "none",
                stroke: !["0", "false"].contains(path[attribute: "stroke"] ?? "1"),
                closed: hasClose, shade: shade))
        }
        return Resolved(paths: result, textRect: resolveTextRect(geometry, scope: scope))
    }

    static func render(_ paths: [Path], x: Int, y: Int, fill: String, stroke: String, openMarkerAttrs: String = "") -> String {
        "<g transform=\"translate(\(x) \(y))\">" + paths.map {
            let strokePart = $0.stroke ? (stroke + (!$0.closed ? openMarkerAttrs : "")) : ""
            // Shading is painted over the shape's own fill, so it follows
            // gradients and images instead of replacing them.
            let overlay = $0.fill && $0.shade != 0 && fill != "none"
                ? "<path d=\"\($0.data)\" fill=\"\($0.shade < 0 ? "#000000" : "#FFFFFF")\" fill-opacity=\"\(abs($0.shade) > 0.3 ? "0.4" : "0.2")\"/>"
                : ""
            if !overlay.isEmpty && !strokePart.isEmpty {
                return "<path d=\"\($0.data)\" fill=\"\(fill)\"/>" + overlay
                    + "<path d=\"\($0.data)\" fill=\"none\"\(strokePart)/>"
            }
            return "<path d=\"\($0.data)\" fill=\"\($0.fill ? fill : "none")\"\(strokePart)/>" + overlay
        }.joined() + "</g>"
    }
}
