import Foundation
import Testing
@testable import PianoLessons

/// OMR_DEBUG=<file.pgm> prints what the reader saw (for tuning).
struct PhotoReaderDebug {
    @Test func dump() throws {
        guard let path = ProcessInfo.processInfo.environment["OMR_DEBUG"],
              let image = GrayImage(pgm: try Data(contentsOf: URL(fileURLWithPath: path))) else { return }
        var page = Page(image)
        page.binarize(); page.straighten()
        print("DBG measure", page.measure(), "space", page.space, "line", page.lineThickness)
        print("DBG staves", page.findStaves(), page.staves.map { "\($0.clef) \($0.hand) sys\($0.system) x\($0.x0)-\($0.x1) y\(Int($0.top))" })
        page.removeStaffLines(); page.findVerticals()
        let score = page.readMusic(title: "")
        print("DBG time", score.timeSignature, "key", score.keySignature)
        for (i, m) in score.measures.enumerated() {
            let f = { (items: [SheetScore.Item]) in items.map { "\($0.notes.isEmpty ? "rest" : $0.notes.joined(separator: "+")):\($0.duration.rawValue)\($0.dotted ? "." : "")" }.joined(separator: " ") }
            print("DBG bar \(i + 1) R[\(f(m.right))] L[\(f(m.left))]")
        }
    }
}

struct PhotoReaderProbe {
    @Test func probe() throws {
        guard let path = ProcessInfo.processInfo.environment["OMR_PROBE"],
              let image = GrayImage(pgm: try Data(contentsOf: URL(fileURLWithPath: path))) else { return }
        let px = Double(ProcessInfo.processInfo.environment["PX"] ?? "0")!
        var page = Page(image)
        page.binarize(); page.straighten(); _ = page.measure(); _ = page.findStaves(); page.removeStaffLines(); page.findVerticals()
        let integral = Page.Integral(page.music, w: page.w, h: page.h)
        let d = page.space
        for v in page.verticals where abs(v.x - px) < d * 1.5 {
            print("PRB vertical x\(v.x) y\(v.y0)-\(v.y1) w\(v.width)")
            for s in page.staves where Double(v.y0) < s.bottom + d * 7 && Double(v.y1) > s.top - d * 7 {
                for p in -8...16 {
                    let y = s.y(p, space: d)
                    guard y >= Double(v.y0) - d * 0.6 && y <= Double(v.y1) + d * 0.6 else { continue }
                    for side in [-1.0, 1.0] {
                        let x0 = side < 0 ? v.x - d * 1.18 + 1 : v.x - 1
                        let x1 = x0 + d * 1.18
                        let centre = integral.density(x0 + d * 0.4, y - d * 0.1, x1 - d * 0.4, y + d * 0.1)
                        let ring = integral.density(x0 + d * 0.05, y - d * 0.45, x1 - d * 0.05, y + d * 0.45)
                        let top = integral.density(x0 + d * 0.3, y - d * 0.5, x1 - d * 0.3, y - d * 0.3)
                        let bottom = integral.density(x0 + d * 0.3, y + d * 0.3, x1 - d * 0.3, y + d * 0.5)
                        let inner = integral.density(x0 + d * 0.2, y - d * 0.22, x1 - d * 0.2, y + d * 0.22)
                        if ring > 0.2 { print(String(format: "PRB p%d side%+.0f inner %.2f centre %.2f ring %.2f top %.2f bottom %.2f hollow %@", p, side, inner, centre, ring, top, bottom, page.hollow(x0, y, integral) ? "Y" : "n")) }
                    }
                }
            }
        }
    }
}
