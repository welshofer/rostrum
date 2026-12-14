import Foundation

/// DrawingML's Office interpolation differs from SVG for endpoint pairs and
/// mirrored three-stop gradients. Intermediate SVG stops bound the error to
/// less than one 8-bit channel step, before rasterization/quantization.
/// Source: Microsoft Open Specifications, Mike Bowen, 2025-04-17:
/// https://learn.microsoft.com/en-us/answers/questions/2248059/non-preset-a-tilerect-behaves-strange-in-case-of-g
/// General multi-stop gradients retain their authored linear interpolation.
enum GradientStops {
    struct Stop {
        var position: Double
        var color: Color
        var alpha: Double
    }

    static func resolved(_ gradient: XML.Element, theme: Theme) -> [Stop] {
        let authored = (gradient.firstChild(named: "a:gsLst")?.children(named: "a:gs") ?? []).map { node in
            let resolved = SVGPaint.resolve(in: node, theme: theme)
            return Stop(position: parsePosition(node[attribute: "pos"]),
                        color: resolved?.color ?? .black, alpha: resolved?.opacity ?? 1)
        }
        return interpolated(authored.sorted { $0.position < $1.position })
    }

    private static func parsePosition(_ raw: String?) -> Double {
        guard let raw, !raw.isEmpty else { return 0 }
        if let intValue = Int(raw), (0...100_000).contains(intValue) {
            return Double(intValue) / 100_000
        }
        guard raw.hasSuffix("%") else { return 0 }
        let number = raw.dropLast()
        guard !number.isEmpty else { return 0 }
        var dotCount = 0
        var hasDigit = false
        for byte in number.utf8 {
            if byte >= 0x30 && byte <= 0x39 {
                hasDigit = true
            } else if byte == 0x2E {
                dotCount += 1
                if dotCount > 1 { return 0 }
            } else {
                return 0
            }
        }
        guard hasDigit, let percent = Double(number), percent.isFinite, percent >= 0, percent <= 100 else {
            return 0
        }
        return percent / 100
    }

    private static let decreasingWeights: [Double] = (0..<32).map { pow(Double($0) / 32, 1.875) }
    private static let increasingWeights: [Double] = (0..<32).map { 1 - pow(1 - Double($0) / 32, 1.875) }

    static func interpolated(_ authored: [Stop]) -> [Stop] {
        guard authored.count == 2 || authored.count == 3,
              authored.first?.position == 0, authored.last?.position == 1 else { return authored }
        if authored.count == 3 {
            guard authored[1].position > 0, authored[1].position < 1,
                  authored[0].color == authored[2].color,
                  authored[0].alpha == authored[2].alpha else { return authored }
        }
        var result: [Stop] = []
        result.reserveCapacity((authored.count - 1) * 32 + 1)
        // At most 65 stops, independent of pixel size or input dimensions.
        for index in 0..<(authored.count - 1) {
            let start = authored[index], end = authored[index + 1]
            let sr = start.color.red, sg = start.color.green, sb = start.color.blue
            let er = end.color.red, eg = end.color.green, eb = end.color.blue
            let rWeights = er > sr ? Self.increasingWeights : Self.decreasingWeights
            let gWeights = eg > sg ? Self.increasingWeights : Self.decreasingWeights
            let bWeights = eb > sb ? Self.increasingWeights : Self.decreasingWeights
            let dr = Double(er - sr), dg = Double(eg - sg), db = Double(eb - sb)
            let dPos = end.position - start.position
            let dAlpha = end.alpha - start.alpha
            for step in 0..<32 {
                let t = Double(step) / 32
                result.append(Stop(position: start.position + dPos * t,
                    color: Color(red: Int((Double(sr) + dr * rWeights[step]).rounded()),
                                 green: Int((Double(sg) + dg * gWeights[step]).rounded()),
                                 blue: Int((Double(sb) + db * bWeights[step]).rounded())),
                    alpha: start.alpha + dAlpha * t))
            }
        }
        result.append(authored.last!)
        return result
    }

    static func svg(_ gradient: XML.Element, theme: Theme) -> String {
        resolved(gradient, theme: theme).map { stop in
            let color = stop.alpha < 1
                ? "rgba(\(stop.color.red),\(stop.color.green),\(stop.color.blue),\(stop.alpha))"
                : "#" + stop.color.hex
            return "<stop offset=\"\(stop.position)\" stop-color=\"\(color)\"/>"
        }.joined()
    }
}
