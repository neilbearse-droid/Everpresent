import Foundation
import Synchronization
import PianoEar

/// What happened in one trial.
public struct TrialResult: Sendable {
    public var trial: String
    public var category: String
    /// Correct verdicts that were legitimate (capped at `required` per step).
    public var hits = 0
    /// Correct verdicts that should have been.
    public var required = 0
    /// Correct verdicts that should not have happened.
    public var falseAccepts = 0
    /// Steps that ran (denominator for false-accept and false-wrong rates).
    public var steps = 0
    /// Wrong-note flags on notes that were not actually played.
    public var falseWrongFlags = 0
    /// Wrong-note flags on notes that really were played but not expected.
    public var trueWrongFlags = 0
    /// Seconds from strike to verdict, for each hit with a known strike time.
    public var latencies: [Double] = []
    /// Human-readable notes about anything that went wrong.
    public var problems: [String] = []
}

public enum Scorer {

    /// Runs one trial the way wait mode would: expect, listen, and on a
    /// correct verdict either expect again (repeated notes) or wait.
    public static func run(_ trial: Trial, config: EarConfig = .default) -> TrialResult {
        var result = TrialResult(trial: trial.name, category: trial.category)
        let analyzer = SpectralAnalyzer(sampleRate: trial.audio.sampleRate, config: config, tuning: trial.tuning)
        let checker = ExpectationChecker(config: config)
        let samples = trial.audio.samples
        let rate = trial.audio.sampleRate
        let chunk = 256   // feed in small buffers, as the audio tap does

        var stepIndex = -1
        var active: Step?
        var completions = 0
        var stepWrong: Set<Int> = []

        func finishStep() {
            guard let s = active else { return }
            result.steps += 1
            result.required += s.required
            result.hits += min(completions, s.required)
            if completions > s.required {
                result.falseAccepts += completions - s.required
                result.problems.append("false accept of \(names(s.expected)) (\(completions) verdicts, \(s.required) allowed)")
            }
            if completions < s.required {
                result.problems.append("missed \(names(s.expected)) (\(completions)/\(s.required))")
            }
            let falseWrong = stepWrong.subtracting(s.played)
            result.falseWrongFlags += falseWrong.count
            result.trueWrongFlags += stepWrong.intersection(s.played).subtracting(s.expected).count
            if !falseWrong.isEmpty { result.problems.append("false wrong flag \(names(falseWrong)) while expecting \(names(s.expected))") }
            active = nil
        }

        var position = 0
        while position < samples.count {
            let n = min(chunk, samples.count - position)
            let frames = samples.withUnsafeBufferPointer { analyzer.process(UnsafeBufferPointer(rebasing: $0[position..<(position + n)])) }
            position += n
            for frame in frames {
                let t = frame.time
                // Step transitions.
                if let s = active, t >= s.deadline { finishStep() }
                if active == nil, stepIndex + 1 < trial.steps.count, t >= trial.steps[stepIndex + 1].expectAt {
                    stepIndex += 1
                    active = trial.steps[stepIndex]
                    completions = 0
                    stepWrong = []
                    checker.expect(active!.expected)
                }
                guard let verdict = checker.process(frame), let s = active else { continue }
                stepWrong.formUnion(verdict.wrong)
                if verdict.isCorrect {
                    completions += 1
                    if completions <= s.strikeTimes.count {
                        result.latencies.append(verdict.decidedAt - s.strikeTimes[completions - 1])
                    }
                    checker.expect(s.expected)   // listen for the next repeat (or a false accept)
                }
            }
        }
        finishStep()
        return result
    }

    /// Runs many trials on all cores.
    public static func runAll(_ trials: [Trial], config: EarConfig = .default) -> [TrialResult] {
        let results = Mutex<[TrialResult?]>(Array(repeating: nil, count: trials.count))
        DispatchQueue.concurrentPerform(iterations: trials.count) { i in
            let r = run(trials[i], config: config)
            results.withLock { $0[i] = r }
        }
        return results.withLock { $0.compactMap { $0 } }
    }

    static func names(_ notes: Set<Int>) -> String {
        notes.sorted().map { Piano.name($0) }.joined(separator: "+")
    }
}

/// Precision and recall per category.
public struct ScoreReport: Sendable {
    public struct Row: Sendable {
        public var category: String
        public var trials = 0
        public var steps = 0
        public var required = 0
        public var hits = 0
        public var falseAccepts = 0
        public var falseWrongFlags = 0
        public var trueWrongFlags = 0
        public var latencies: [Double] = []

        public var recall: Double { required == 0 ? .nan : Double(hits) / Double(required) }
        /// False accepts per step.
        public var falseAcceptRate: Double { steps == 0 ? 0 : Double(falseAccepts) / Double(steps) }
        /// False wrong-note flags per step.
        public var falseWrongRate: Double { steps == 0 ? 0 : Double(falseWrongFlags) / Double(steps) }
        public var meanLatencyMs: Double { latencies.isEmpty ? .nan : latencies.reduce(0, +) / Double(latencies.count) * 1000 }
        public var p95LatencyMs: Double {
            guard !latencies.isEmpty else { return .nan }
            let s = latencies.sorted()
            return s[min(s.count - 1, Int(Double(s.count) * 0.95))] * 1000
        }
    }

    public var rows: [Row]
    public var results: [TrialResult]

    public init(results: [TrialResult]) {
        self.results = results
        var byCategory: [String: Row] = [:]
        var order: [String] = []
        for r in results {
            if byCategory[r.category] == nil { byCategory[r.category] = Row(category: r.category); order.append(r.category) }
            byCategory[r.category]!.trials += 1
            byCategory[r.category]!.steps += r.steps
            byCategory[r.category]!.required += r.required
            byCategory[r.category]!.hits += r.hits
            byCategory[r.category]!.falseAccepts += r.falseAccepts
            byCategory[r.category]!.falseWrongFlags += r.falseWrongFlags
            byCategory[r.category]!.trueWrongFlags += r.trueWrongFlags
            byCategory[r.category]!.latencies += r.latencies
        }
        rows = order.map { byCategory[$0]! }
    }

    public func row(_ category: String) -> Row? { rows.first { $0.category == category } }

    /// The acceptance bars from the build spec (section 5.7).
    public static let bars: [(category: String, recall: Double)] = [
        ("single", 0.98), ("interval", 0.95), ("triad", 0.90),
        ("real single", 0.98), ("real interval", 0.95), ("real triad", 0.90),
    ]

    public func formatted(showProblems: Bool = false) -> String {
        func pct(_ x: Double) -> String { x.isNaN ? "    -" : String(format: "%5.1f%%", x * 100) }
        func ms(_ x: Double) -> String { x.isNaN ? "   -" : String(format: "%4.0f", x) }
        var lines: [String] = []
        lines.append("category              trials  recall  false-acc  false-wrong  true-wrong  latency ms (mean/p95)")
        lines.append(String(repeating: "-", count: 96))
        for r in rows {
            let cat = r.category.padding(toLength: 21, withPad: " ", startingAt: 0)
            lines.append("\(cat) \(String(format: "%6d", r.trials))  \(pct(r.recall))  \(pct(r.falseAcceptRate))     \(pct(r.falseWrongRate))      \(String(format: "%5d", r.trueWrongFlags))      \(ms(r.meanLatencyMs)) / \(ms(r.p95LatencyMs))")
        }
        lines.append("")
        for bar in Self.bars {
            guard let r = row(bar.category) else { continue }
            let recallOK = r.recall >= bar.recall
            let wrongOK = r.falseWrongRate < 0.01
            lines.append("bar \(bar.category): recall \(pct(r.recall)) (need \(pct(bar.recall))) \(recallOK ? "PASS" : "FAIL"); false wrong \(pct(r.falseWrongRate)) (need < 1%) \(wrongOK ? "PASS" : "FAIL")")
        }
        if showProblems {
            lines.append("")
            for r in results where !r.problems.isEmpty {
                lines.append("[\(r.category)] \(r.trial): " + r.problems.joined(separator: "; "))
            }
        }
        return lines.joined(separator: "\n")
    }
}

extension Scorer {
    /// Frame-by-frame dump of one trial: strikes, verdicts, and the expected
    /// keys' salience against their floor. For tuning.
    public static func trace(_ trial: Trial, config: EarConfig = .default) -> String {
        let analyzer = SpectralAnalyzer(sampleRate: trial.audio.sampleRate, config: config, tuning: trial.tuning)
        let detector = StrikeDetector(config: config)
        let checker = ExpectationChecker(config: config)
        let keys = Set(trial.steps.flatMap { $0.expected }).union(trial.steps.flatMap { $0.played }).sorted()
        var lines = ["trace: \(trial.name) [\(trial.category)] keys \(keys.map { Piano.name($0) })"]
        let frames = analyzer.process(trial.audio.samples)
        if let first = trial.steps.first { checker.expect(first.expected) }
        for f in frames {
            let sf = detector.process(f)
            let v = checker.process(sf)
            guard sf.isReady else { lines.append(String(format: "%6.3f warming (warm=%d) ", f.time, f.isWarm ? 1 : 0) + keys.map { String(format: "%@ %6.1f", Piano.name($0), f.salienceDB[Piano.index($0)]) }.joined(separator: " ")); continue }
            var line = String(format: "%6.3f flux %5.2f%@ ", f.time, f.flux, f.isOnset ? "*" : " ")
            for k in keys {
                let i = Piano.index(k)
                line += String(format: "%@ %6.1f (fl %6.1f f0 %6.1f%@)  ", Piano.name(k), f.salienceDB[i], detector.noiseFloor?.keyDB[i] ?? -999, f.fundamentalDB[i], f.strictFundamental[i] ? "" : "!")
            }
            if !sf.strikes.isEmpty { line += "STRIKES " + sf.strikes.map { "\(Piano.name($0.midi))(+\(Int($0.aboveFloorDB)))" }.joined(separator: ",") }
            if let v { line += "  VERDICT \(v.isCorrect ? "ok" : "no") matched \(names(v.matched)) wrong \(names(v.wrong))" ; checker.expect(v.expected) }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }
}
