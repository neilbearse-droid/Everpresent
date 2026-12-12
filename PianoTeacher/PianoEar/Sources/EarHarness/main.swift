// ear-harness: runs every fixture through the checker and prints precision
// and recall per category.
//
//   swift run -c release ear-harness                 synthetic + real fixtures
//   swift run -c release ear-harness --problems      also list each failure
//   swift run -c release ear-harness --only single   one category (substring match)
//   swift run -c release ear-harness --real-only     skip the synthetic set
//   swift run -c release ear-harness --real <dir>    fixtures somewhere else
//
import Foundation
import EarScoring
import PianoEar

var args = CommandLine.arguments.dropFirst()
var showProblems = false
var only: String?
var realOnly = false
var trace: String?
var realDir = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Tests/Fixtures/real")

while let a = args.popFirst() {
    switch a {
    case "--problems": showProblems = true
    case "--only": only = args.popFirst()
    case "--real-only": realOnly = true
    case "--trace": trace = args.popFirst()
    case "--real": if let d = args.popFirst() { realDir = URL(fileURLWithPath: d) }
    default:
        print("unknown option \(a)")
        exit(2)
    }
}

let started = Date()
var trials: [Trial] = realOnly ? [] : SyntheticFixtures.all()
let real = RealFixtures.load(from: realDir)
trials += real
if let only { trials = trials.filter { $0.category.contains(only) } }
print("Running \(trials.count) trials (\(real.count) from real recordings in \(realDir.path))...")

if let trace {
    // Frame-by-frame dump of the first matching trial.
    guard let t = trials.first(where: { $0.name.contains(trace) }) else { print("no trial matches"); exit(1) }
    print(Scorer.trace(t))
    exit(0)
}

let results = Scorer.runAll(trials)
let report = ScoreReport(results: results)
print(report.formatted(showProblems: showProblems))
print(String(format: "\n%.1f s", Date().timeIntervalSince(started)))
