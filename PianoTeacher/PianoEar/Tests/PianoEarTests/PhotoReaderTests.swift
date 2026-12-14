import Foundation
import Testing
@testable import PianoLessons

/// The iPad's own sheet-music reader, scored against engraved test pages.
/// Pages come from tools/engrave_page.py; set OMR_FIXTURES=<dir of
/// <lesson-id>[~n].pgm> to run the full set. A few pages are committed.
struct PhotoReaderTests {
    struct Score { var expected = 0, found = 0, right = 0, sequenceRight = 0 }

    static func compare(_ truth: Lesson, _ read: Lesson) -> Score {
        var s = Score()
        for hand in [Hand.right, .left] {
            let a = truth.events.filter { $0.hand == hand && !$0.isRest }
            let b = read.events.filter { $0.hand == hand && !$0.isRest }
            s.expected += a.count
            s.found += b.count
            let bSet = Set(b.map { "\($0.beat)|\($0.notes)" })
            s.right += a.filter { bSet.contains("\($0.beat)|\($0.notes)") }.count
            // Notes in the right order, ignoring timing (longest common subsequence).
            let x = a.map(\.notes), y = b.map(\.notes)
            var dp = Array(repeating: Array(repeating: 0, count: y.count + 1), count: x.count + 1)
            for i in 0..<x.count { for j in 0..<y.count { dp[i + 1][j + 1] = x[i] == y[j] ? dp[i][j] + 1 : max(dp[i][j + 1], dp[i + 1][j]) } }
            s.sequenceRight += dp[x.count][y.count]
        }
        return s
    }

    static func run(dir: URL) -> [(String, Score, Double)] {
        let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "pgm" }.sorted { $0.path < $1.path }
        var out: [(String, Score, Double)] = []
        for f in files {
            let id = f.deletingPathExtension().lastPathComponent.components(separatedBy: "~")[0]
            guard let truth = LessonLibrary.lesson(id), let data = try? Data(contentsOf: f), let image = GrayImage(pgm: data) else { continue }
            guard let result = try? PhotoReader.read(image) else {
                out.append((f.lastPathComponent, Score(expected: truth.events.filter { !$0.isRest }.count), 0)); continue
            }
            let built = result.score.lesson(id: "my-test")
            out.append((f.lastPathComponent, compare(truth, built.lesson), result.confidence))
        }
        return out
    }

    @Test func readsEngravedPages() throws {
        let env = ProcessInfo.processInfo.environment["OMR_FIXTURES"]
        let dir = env.map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures/omr")
        let results = Self.run(dir: dir)
        guard !results.isEmpty else { return }
        var total = Score()
        for (name, s, confidence) in results {
            total.expected += s.expected; total.found += s.found; total.right += s.right; total.sequenceRight += s.sequenceRight
            print(String(format: "OMR %-44@ notes %3d read %3d exact %5.1f%% order %5.1f%% conf %.2f", name as NSString, s.expected, s.found,
                         100 * Double(s.right) / Double(max(1, s.expected)), 100 * Double(s.sequenceRight) / Double(max(1, s.expected)), confidence))
        }
        let exact = Double(total.right) / Double(max(1, total.expected))
        let order = Double(total.sequenceRight) / Double(max(1, total.expected))
        let precision = Double(total.right) / Double(max(1, total.found))
        print(String(format: "OMR TOTAL exact %.1f%% in-order %.1f%% precision %.1f%%", 100 * exact, 100 * order, 100 * precision))
        if env == nil { #expect(exact >= 0.9, "committed pages should read well") }
    }
}
