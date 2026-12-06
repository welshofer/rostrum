import Foundation
import Rostrum
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

func failUsage(_ message: String) -> Never {
    FileHandle.standardError.write(Data("render-profile: \(message)\n".utf8))
    exit(2)
}

let args = CommandLine.arguments
guard args.count >= 3 && args.count <= 4, !args[1].isEmpty else {
    failUsage("usage: render-profile <deck.pptx> <iterations> [output-prefix]")
}
guard let count = Int(args[2]), count > 0 else {
    failUsage("iterations must be a positive integer, got '\(args[2])'")
}
let outputPrefix: String?
if args.count == 4 {
    guard !args[3].isEmpty else { failUsage("output prefix must not be empty") }
    outputPrefix = args[3]
} else {
    outputPrefix = nil
}
let deck = try Presentation(contentsOf: URL(fileURLWithPath: args[1]))
let clock = ContinuousClock()
var samples: [Double] = []
for i in 0..<count {
    let start = clock.now
    let result = try deck.renderSVGReportingProblems(slideAt: 0)
    let elapsed = start.duration(to: clock.now).components
    samples.append(Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15)
    if i == 0, let prefix = outputPrefix {
        try Data(result.svg.utf8).write(to: URL(fileURLWithPath: prefix + ".svg"))
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(result.problems.fidelityIssues).write(to: URL(fileURLWithPath: prefix + ".issues.json"))
    }
}
print(samples)
