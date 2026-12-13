import Foundation
import Testing
@testable import PianoLessons

/// Writes every lesson's layout as JSON when LAYOUT_DUMP=<dir> is set, for
/// tools/render_scores.py to draw. Does nothing otherwise.
struct LayoutDumpTests {
    @Test func dump() throws {
        guard let dir = ProcessInfo.processInfo.environment["LAYOUT_DUMP"] else { return }
        for lesson in LessonLibrary.all {
            let l = ScoreLayout(lesson: lesson)
            func st(_ s: ScoreLayout.Staff) -> String { s == .treble ? "t" : "b" }
            let obj: [String: Any] = [
                "title": lesson.title, "width": l.width, "above": l.spaceAbove, "below": l.spaceBelow, "header": l.headerWidth, "final": l.finalBarline,
                "bars": l.barlines, "ts": [l.timeSignature.top, l.timeSignature.bottom, l.timeSignature.x],
                "key": l.keySignature.map { ["s": st($0.staff), "x": $0.x, "step": $0.step, "acc": "\($0.accidental)"] },
                "heads": l.heads.map { ["s": st($0.staff), "x": $0.x, "step": $0.step, "kind": "\($0.kind)", "acc": $0.accidental.map { "\($0)" } ?? "", "dot": $0.dotted, "ledgers": $0.ledgers, "e": $0.eventIndex, "dx": $0.xOffset, "col": $0.accidentalColumn] },
                "stems": l.stems.map { ["s": st($0.staff), "x": $0.x, "from": $0.fromStep, "to": $0.toStep, "up": $0.up, "flags": $0.flags, "e": $0.eventIndex] },
                "rests": l.rests.map { ["s": st($0.staff), "x": $0.x, "kind": "\($0.kind)", "step": $0.step, "dot": $0.dotted, "e": $0.eventIndex] },
                "fingers": l.fingers.map { ["s": st($0.staff), "x": $0.x, "step": $0.step, "n": $0.number, "e": $0.eventIndex] },
            ]
            try JSONSerialization.data(withJSONObject: obj).write(to: URL(fileURLWithPath: "\(dir)/\(lesson.id).json"))
        }
    }
}
