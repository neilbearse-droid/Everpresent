import Foundation

// PhotoReader: reads a photo of printed sheet music on the iPad itself, with
// no internet. It is a classic optical music reader, tuned for the simple,
// clearly printed music beginners use:
//
//  1. Ink: an adaptive threshold copes with shadows and grey paper.
//  2. Straighten: tries small rotations and keeps the one where the staff
//     lines line up best.
//  3. Measure: the most common ink and gap heights give the staff-line
//     thickness and the staff space (the distance between lines), which
//     sets the scale for everything else.
//  4. Staves: rows full of ink, in groups of five evenly spaced lines.
//     Two staves joined by a line on the left make a grand staff.
//  5. Remove the staff lines (keeping anything thicker than a line).
//  6. Stems and bar lines: tall thin vertical strokes.
//  7. Noteheads: solid ovals at the end of a stem, or hollow ones (half
//     and whole notes), on a line or in a space.
//  8. Lengths from beams, flags, hollow heads and dots; accidentals from the
//     strokes to the left of a head; rests from their shapes.
//  9. Pitches from the clef, the key signature and accidentals, then bars.
//
// It returns a SheetScore, which the fix-up screen lets a grown-up check
// and correct before it becomes a lesson. Claude reads harder pages.

public struct GrayImage: Sendable {
    public var width: Int
    public var height: Int
    /// 0 = black, 255 = white, row by row.
    public var pixels: [UInt8]

    public init(width: Int, height: Int, pixels: [UInt8]) {
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    /// Reads a binary PGM (P5), as the test pages are stored.
    public init?(pgm data: Data) {
        let bytes = [UInt8](data)
        var fields: [Int] = []
        var i = 2
        guard bytes.count > 2, bytes[0] == 0x50, bytes[1] == 0x35 else { return nil }
        while fields.count < 3 && i < bytes.count {
            while i < bytes.count, bytes[i] == 0x20 || bytes[i] == 0x0A || bytes[i] == 0x0D || bytes[i] == 0x09 { i += 1 }
            if i < bytes.count, bytes[i] == 0x23 { while i < bytes.count, bytes[i] != 0x0A { i += 1 }; continue }
            var n = 0
            while i < bytes.count, (0x30...0x39).contains(bytes[i]) { n = n * 10 + Int(bytes[i] - 0x30); i += 1 }
            fields.append(n)
        }
        i += 1
        guard fields.count == 3, bytes.count >= i + fields[0] * fields[1] else { return nil }
        self.init(width: fields[0], height: fields[1], pixels: Array(bytes[i..<(i + fields[0] * fields[1])]))
    }
}

public enum PhotoReader {
    public enum Failure: Error, LocalizedError, Equatable {
        case noStaves
        case noNotes

        public var errorDescription: String? {
            switch self {
            case .noStaves: "I couldn't find any staff lines. Try a straighter, brighter photo of one page, filling the frame."
            case .noNotes: "I found the staves but couldn't read any notes. Try a sharper photo, or ask Claude to read it."
            }
        }
    }

    public struct Result: Sendable {
        public var score: SheetScore
        /// How sure the reader is, 0...1 (share of bars whose lengths add up).
        public var confidence: Double
        public var staves: Int
    }

    public static func read(_ image: GrayImage, title: String = "") throws -> Result {
        var page = Page(image)
        page.binarize()
        page.straighten()
        guard page.measure(), page.findStaves() else { throw Failure.noStaves }
        page.removeStaffLines()
        page.findVerticals()
        let score = page.readMusic(title: title)
        guard score.measures.contains(where: { m in m.right.contains { !$0.isRest } || m.left.contains { !$0.isRest } }) else {
            throw Failure.noNotes
        }
        return Result(score: score, confidence: page.confidence, staves: page.staves.count)
    }
}

// MARK: - The page being read

struct Staff {
    /// y of the five lines, top to bottom.
    var lines: [Double]
    var x0: Int
    var x1: Int
    var clef: Clef = .treble
    var hand: Hand = .right
    var system = 0
    var top: Double { lines[0] }
    var bottom: Double { lines[4] }
    /// Position: 0 = bottom line, 8 = top line, odd numbers are spaces.
    func y(_ position: Int, space: Double) -> Double { bottom - Double(position) * space / 2 }
    func position(of y: Double, space: Double) -> Int { Int(((bottom - y) / (space / 2)).rounded()) }
}

enum Clef {
    case treble, bass
    /// Diatonic step (C0 = 0) of the bottom line.
    var bottomStep: Int { self == .treble ? 4 * 7 + 2 : 2 * 7 + 4 }   // E4, G2
}

struct Vertical {
    var x: Double
    var y0: Int
    var y1: Int
    var width: Int
    var length: Int { y1 - y0 + 1 }
}

struct Head {
    var x: Double          // left edge
    var y: Double
    var position: Int
    var filled: Bool
    var staff: Int
    var stem: Int?         // index into verticals
    var accidental: Int?   // +1, -1, 0 (natural)
}

struct Page {
    var gray: GrayImage
    var w: Int
    var h: Int
    /// 1 = ink.
    var ink: [UInt8]
    /// Ink with staff lines taken out.
    var music: [UInt8] = []
    var lineThickness = 2
    var space: Double = 16
    var staves: [Staff] = []
    var verticals: [Vertical] = []
    var confidence = 0.0

    init(_ image: GrayImage) {
        gray = image
        w = image.width
        h = image.height
        ink = [UInt8](repeating: 0, count: w * h)
    }

    @inline(__always) func at(_ a: [UInt8], _ x: Int, _ y: Int) -> Bool {
        x >= 0 && y >= 0 && x < w && y < h && a[y * w + x] != 0
    }

    // MARK: 1. Ink

    mutating func binarize() {
        // Local mean over a window ~1/40 of the page, via an integral image.
        var integral = [Int](repeating: 0, count: (w + 1) * (h + 1))
        for y in 0..<h {
            var row = 0
            for x in 0..<w {
                row += Int(gray.pixels[y * w + x])
                integral[(y + 1) * (w + 1) + x + 1] = integral[y * (w + 1) + x + 1] + row
            }
        }
        let r = max(8, max(w, h) / 40)
        for y in 0..<h {
            let ya = max(0, y - r), yb = min(h, y + r + 1)
            for x in 0..<w {
                let xa = max(0, x - r), xb = min(w, x + r + 1)
                let sum = integral[yb * (w + 1) + xb] - integral[ya * (w + 1) + xb] - integral[yb * (w + 1) + xa] + integral[ya * (w + 1) + xa]
                let count = (yb - ya) * (xb - xa)
                let p = Int(gray.pixels[y * w + x])
                ink[y * w + x] = p * count * 100 < sum * 78 && p < 215 ? 1 : 0
            }
        }
    }

    // MARK: 2. Straighten

    /// Shears the ink so staff lines run straight across (small angles only).
    mutating func straighten() {
        var best = 0.0, bestScore = -1.0
        // A coarse search over about ±3°, then a finer one around the best.
        let coarse = (-15...15).map { Double($0) * 0.0035 }
        for pass in 0..<2 {
          let slopes = pass == 0 ? coarse : (-6...6).map { best + Double($0) * 0.0006 }
          for slope in slopes {
            var rows = [Int](repeating: 0, count: h + 400)
            for y in stride(from: 0, to: h, by: 1) {
                for x in stride(from: 0, to: w, by: 3) where ink[y * w + x] != 0 {
                    let r = y - Int((Double(x - w / 2) * slope).rounded()) + 200
                    if r >= 0 && r < rows.count { rows[r] += 1 }
                }
            }
            let score = rows.reduce(0.0) { $0 + Double($1) * Double($1) }
            if score > bestScore { bestScore = score; best = slope }
          }
        }
        guard best != 0 else { return }
        var out = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let sy = y + Int((Double(x - w / 2) * best).rounded())
                if sy >= 0 && sy < h { out[y * w + x] = ink[sy * w + x] }
            }
        }
        ink = out
    }

    // MARK: 3. Measure

    mutating func measure() -> Bool {
        var blackRuns = [Int](repeating: 0, count: 64)
        var whiteRuns = [Int](repeating: 0, count: 128)
        for x in stride(from: 0, to: w, by: 2) {
            var run = 0
            var isInk = false
            for y in 0..<h {
                let v = ink[y * w + x] != 0
                if v == isInk { run += 1; continue }
                if isInk { if run < 64 { blackRuns[run] += 1 } } else if run < 128 { whiteRuns[run] += 1 }
                isInk = v
                run = 1
            }
        }
        guard let t = blackRuns.indices.dropFirst().max(by: { blackRuns[$0] < blackRuns[$1] }),
              let g = whiteRuns.indices.dropFirst(3).max(by: { whiteRuns[$0] < whiteRuns[$1] }) else { return false }
        lineThickness = max(1, t)
        space = Double(g + t)
        return space >= 6
    }

    // MARK: 4. Staves

    mutating func findStaves() -> Bool {
        var rows = [Int](repeating: 0, count: h)
        for y in 0..<h {
            var n = 0
            for x in 0..<w where ink[y * w + x] != 0 { n += 1 }
            rows[y] = n
        }
        let maxRow = rows.max() ?? 0
        guard maxRow > w / 5 else { return false }
        // Rows long enough to be staff lines, merged into line centres.
        var centres: [Double] = []
        var y = 0
        while y < h {
            if rows[y] >= maxRow * 45 / 100 {
                var y2 = y, weight = 0.0, total = 0.0
                while y2 < h && rows[y2] >= maxRow * 30 / 100 { weight += Double(y2) * Double(rows[y2]); total += Double(rows[y2]); y2 += 1 }
                centres.append(weight / max(1, total))
                y = y2
            } else { y += 1 }
        }
        // Five evenly spaced lines make a staff.
        var i = 0
        let tolerance = max(2.0, space * 0.3)
        while i + 4 < centres.count {
            let group = Array(centres[i...(i + 4)])
            let gaps = zip(group.dropFirst(), group).map { $0 - $1 }
            if gaps.allSatisfy({ abs($0 - space) <= tolerance }) {
                staves.append(Staff(lines: group, x0: 0, x1: w - 1))
                i += 5
            } else { i += 1 }
        }
        guard !staves.isEmpty else { return false }
        space = staves.flatMap { s in zip(s.lines.dropFirst(), s.lines).map { $0 - $1 } }.reduce(0, +) / Double(staves.count * 4)
        // Where each staff starts and ends: the longest stretch where at
        // least three of its lines have ink (a slight tilt is allowed for).
        for k in staves.indices {
            let ys = staves[k].lines.map { Int($0.rounded()) }
            var bestStart = 0, bestLength = 0, start = -1, gap = 0
            for x in 0..<w {
                let on = ys.filter { yc in (-2...2).contains { at(ink, x, yc + $0) } }.count >= 3
                if on {
                    if start < 0 { start = x }
                    gap = 0
                    if x - start + 1 > bestLength { bestLength = x - start + 1; bestStart = start }
                } else if start >= 0 {
                    gap += 1
                    if Double(gap) > space { start = -1; gap = 0 }
                }
            }
            staves[k].x0 = bestStart
            staves[k].x1 = bestStart + bestLength - 1
        }
        // Grand staves: two staves joined by a line down the left edge.
        var system = 0
        var k = 0
        while k < staves.count {
            staves[k].system = system
            if k + 1 < staves.count, joined(staves[k], staves[k + 1]) {
                staves[k].clef = .treble; staves[k].hand = .right
                staves[k + 1].clef = .bass; staves[k + 1].hand = .left
                staves[k + 1].system = system
                k += 2
            } else {
                staves[k].clef = clefOfSingle(staves[k])
                staves[k].hand = staves[k].clef == .bass ? .left : .right
                k += 1
            }
            system += 1
        }
        return true
    }

    func joined(_ a: Staff, _ b: Staff) -> Bool {
        guard b.top - a.bottom < space * 12 else { return false }
        let ya = Int(a.bottom) + 2, yb = Int(b.top) - 2
        guard yb > ya else { return false }
        let x0 = max(0, min(a.x0, b.x0) - Int(space))
        for x in x0...min(w - 1, x0 + Int(space * 2.5)) {
            var n = 0
            for y in ya...yb where at(ink, x, y) || at(ink, x + 1, y) { n += 1 }
            if n >= (yb - ya + 1) * 9 / 10 { return true }
        }
        return false
    }

    /// A lone staff: a treble clef reaches well above the top line.
    func clefOfSingle(_ s: Staff) -> Clef {
        // A treble clef reaches well above the top line and below the
        // bottom line; a bass clef stays inside the staff. Count the rows
        // with ink (not the amount of ink, which blur changes).
        let xa = max(0, s.x0), xb = min(w - 1, s.x0 + Int(space * 3.5))
        func rows(_ from: Double, _ to: Double) -> Int {
            var n = 0
            // A tightly cropped photo can put these rows off the image: clamp,
            // and an empty range (lo >= hi) simply counts nothing.
            let lo = max(0, Int(from)), hi = min(h, Int(to))
            guard hi > lo else { return 0 }
            for y in lo..<hi where (xa...xb).contains(where: { at(ink, $0, y) }) { n += 1 }
            return n
        }
        let above = rows(s.top - space * 2.2, s.top - space * 0.4)
        let below = rows(s.bottom + space * 0.4, s.bottom + space * 1.6)
        return Double(above + below) > space * 1.2 ? .treble : .bass
    }

    // MARK: 5. Remove staff lines

    mutating func removeStaffLines() {
        music = ink
        let half = lineThickness / 2 + 1
        for s in staves {
            var ys = s.lines
            // Ledger-line rows too, up to five each way.
            for k in 1...5 { ys.append(s.top - Double(k) * space); ys.append(s.bottom + Double(k) * space) }
            for yc in ys {
                let c = Int(yc.rounded())
                for x in max(0, s.x0 - Int(space))...min(w - 1, s.x1 + Int(space)) {
                    // Only clear where the ink is no taller than a line.
                    var top = c, bottom = c
                    guard (c - half...c + half).contains(where: { at(music, x, $0) }) else { continue }
                    while top > c - half - 2, at(music, x, top - 1) { top -= 1 }
                    while bottom < c + half + 2, at(music, x, bottom + 1) { bottom += 1 }
                    if bottom - top + 1 <= lineThickness + 2 {
                        for y in max(0, c - half)...min(h - 1, c + half) { music[y * w + x] = 0 }
                    }
                }
            }
        }
    }

    // MARK: 6. Stems and bar lines

    mutating func findVerticals() {
        let minLength = Int(space * 2.3)
        var raw: [Vertical] = []
        for x in 0..<w {
            var y = 0
            while y < h {
                if music[y * w + x] != 0 {
                    var y2 = y
                    while y2 + 1 < h, music[(y2 + 1) * w + x] != 0 || (y2 + 2 < h && music[(y2 + 2) * w + x] != 0) { y2 += 1 }
                    if y2 - y + 1 >= minLength { raw.append(Vertical(x: Double(x), y0: y, y1: y2, width: 1)) }
                    y = y2 + 1
                } else { y += 1 }
            }
        }
        // Merge neighbouring columns into one stroke.
        raw.sort { ($0.x, $0.y0) < ($1.x, $1.y0) }
        var merged: [Vertical] = []
        for v in raw {
            if let k = merged.lastIndex(where: { Double(v.x) - ($0.x + Double($0.width - 1) / 2 + Double($0.width) / 2) <= 1.01
                    && min($0.y1, v.y1) - max($0.y0, v.y0) > min($0.length, v.length) / 2 }) {
                var m = merged[k]
                let left = m.x - Double(m.width - 1) / 2
                m.width += 1
                m.x = left + Double(m.width - 1) / 2
                m.y0 = min(m.y0, v.y0); m.y1 = max(m.y1, v.y1)
                merged[k] = m
            } else { merged.append(v) }
        }
        // Strokes much wider than a stem are not stems (clef bodies, blobs).
        // Stems and bar lines are thin; the sides of stacked whole notes are not.
        verticals = merged.filter { $0.width <= lineThickness * 2 + 2 }
    }

    // MARK: 7-9. Reading the music

    /// Sum of ink in a rectangle (via a lazily built integral image).
    struct Integral {
        var w: Int, h: Int
        var sums: [Int32]
        init(_ a: [UInt8], w: Int, h: Int) {
            self.w = w; self.h = h
            sums = [Int32](repeating: 0, count: (w + 1) * (h + 1))
            for y in 0..<h {
                var row: Int32 = 0
                for x in 0..<w {
                    row += Int32(a[y * w + x])
                    sums[(y + 1) * (w + 1) + x + 1] = sums[y * (w + 1) + x + 1] + row
                }
            }
        }
        func density(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> Double {
            let xa = max(0, min(w, Int(x0.rounded()))), xb = max(0, min(w, Int(x1.rounded())))
            let ya = max(0, min(h, Int(y0.rounded()))), yb = max(0, min(h, Int(y1.rounded())))
            guard xb > xa, yb > ya else { return 0 }
            let s = sums[yb * (w + 1) + xb] - sums[ya * (w + 1) + xb] - sums[yb * (w + 1) + xa] + sums[ya * (w + 1) + xa]
            return Double(s) / Double((xb - xa) * (yb - ya))
        }
    }

    mutating func readMusic(title: String) -> SheetScore {
        let integral = Integral(music, w: w, h: h)
        let d = space
        var measuresBySystem: [[SheetScore.Measure]] = []
        var keySig = 0
        var goodBars = 0, allBars = 0
        let systems = Dictionary(grouping: staves.indices, by: { staves[$0].system }).sorted { $0.key < $1.key }
        for (_, members) in systems {
            // Bar lines: strokes spanning a whole staff (or the whole system).
            let sysTop = staves[members.first!].top, sysBottom = staves[members.last!].bottom
            // The earliest note in any staff of the system (a staff can start with a rest).
            let start = members.map { musicStart(staves[$0], integral) }.min() ?? 0
            var used = Set<Int>()
            var staffItems: [Int: [ReadItem]] = [:]
            for k in members { staffItems[k] = readStaff(k, from: Double(start), integral: integral, usedStems: &used) }
            var bars: [Double] = []
            for (vi, v) in verticals.enumerated() where v.x > Double(start) + d && !used.contains(vi) {
                let spans = members.contains { k in Double(v.y0) <= staves[k].top + d * 0.6 && Double(v.y1) >= staves[k].bottom - d * 0.6 }
                guard spans, Double(v.y0) >= sysTop - d * 1.5, Double(v.y1) <= sysBottom + d * 1.5 else { continue }
                // A stem with a head is not a bar line: bar lines have no ink beside their ends.
                let ends = [Double(v.y0), Double(v.y1)]
                let blob = ends.contains { y in
                    integral.density(v.x - d * 1.3, y - d * 0.6, v.x - 1, y + d * 0.6) > 0.3 ||
                    integral.density(v.x + 2, y - d * 0.6, v.x + d * 1.3, y + d * 0.6) > 0.3
                }
                if !blob, bars.last.map({ v.x - $0 > d * 1.2 }) ?? true { bars.append(v.x) }
            }
            let staffEnd = Double(members.map { staves[$0].x1 }.max() ?? w)
            if bars.last.map({ staffEnd - $0 > d * 2.5 }) ?? true { bars.append(staffEnd) }
            var systemMeasures = Array(repeating: SheetScore.Measure(), count: bars.count)
            for k in members {
                let staff = staves[k]
                let key = keySignature(staff, from: Double(staff.x0) + d * 3.0, to: Double(start), integral)
                if staff.hand == .right || members.count == 1 { keySig = key }
                let items = staffItems[k] ?? []
                // Into bars, applying the key and accidentals.
                var b = 0
                var heldAccidentals: [Int: Int] = [:]
                for item in items {
                    while b < bars.count - 1 && item.x > bars[b] { b += 1; heldAccidentals = [:] }
                    var notes: [String] = []
                    for (position, accidental) in item.heads {
                        let step = staff.clef.bottomStep + position
                        let letter = step % 7, octave = step / 7
                        if let a = accidental { heldAccidentals[step] = a }
                        let alter = heldAccidentals[step] ?? keyAlter(letter: letter, key: key)
                        let midi = (octave + 1) * 12 + [0, 2, 4, 5, 7, 9, 11][letter] + alter
                        notes.append(SheetScore.name(midi, flats: key < 0))
                    }
                    let entry = SheetScore.Item(notes: notes, duration: item.length, dotted: item.dotted)
                    systemMeasures[b][staff.hand].append(entry)
                }
            }
            // Drop bars that are empty in every staff (a stray line).
            measuresBySystem.append(systemMeasures.filter { !$0.right.isEmpty || !$0.left.isEmpty })
        }
        let measures = measuresBySystem.flatMap { $0 }
        // Time signature from what the bars add up to.
        var counts: [Double: Int] = [:]
        for m in measures {
            let total = max(m.right.reduce(0) { $0 + $1.beats }, m.left.reduce(0) { $0 + $1.beats })
            counts[total, default: 0] += 1
        }
        let barBeats = counts.filter { [2, 3, 4].contains($0.key) }.max { $0.value < $1.value }?.key ?? 4
        for m in measures {
            allBars += 1
            let r = m.right.reduce(0) { $0 + $1.beats }, l = m.left.reduce(0) { $0 + $1.beats }
            if (m.right.isEmpty || abs(r - barBeats) < 0.01) && (m.left.isEmpty || abs(l - barBeats) < 0.01) { goodBars += 1 }
        }
        confidence = allBars == 0 ? 0 : Double(goodBars) / Double(allBars)
        return SheetScore(title: title, tempo: 90, timeSignature: [Int(barBeats), 4], keySignature: keySig, measures: measures)
    }

    func keyAlter(letter: Int, key: Int) -> Int {
        // letter: 0 = C ... 6 = B
        let sharps = [3, 0, 4, 1, 5, 2, 6]     // F C G D A E B
        let flats = [6, 2, 5, 1, 4, 0, 3]      // B E A D G C F
        if key > 0 { return sharps.prefix(key).contains(letter) ? 1 : 0 }
        if key < 0 { return flats.prefix(-key).contains(letter) ? -1 : 0 }
        return 0
    }

    /// Where the notes start: after the clef, key and time signatures. The
    /// first stem with a head at an end, or the first whole note.
    func musicStart(_ s: Staff, _ integral: Integral) -> Int {
        let d = space
        var from = Double(s.x0) + d * 3.0
        // Skip a time signature: two big digits filling both halves of the staff.
        var x = from
        while x < Double(s.x0) + d * 16 {
            let upper = integral.density(x, s.top + d * 0.15, x + d * 1.2, s.y(4, space: d) - d * 0.15)
            let lower = integral.density(x, s.y(4, space: d) + d * 0.15, x + d * 1.2, s.bottom - d * 0.15)
            let outside = integral.density(x, s.top - d * 1.2, x + d * 1.2, s.top - d * 0.3)
                + integral.density(x, s.bottom + d * 0.3, x + d * 1.2, s.bottom + d * 1.2)
            if upper > 0.28 && lower > 0.28 && outside < 0.1 { from = max(from, x + d * 1.4) }
            x += 1
        }
        var best = Double(s.x1)
        let candidates = verticals.filter { $0.x > from && Double($0.y0) < s.bottom + d * 4 && Double($0.y1) > s.top - d * 4 && Double($0.length) < d * 8 }
            .sorted { $0.x < $1.x }
        search: for v in candidates {
            for y in [Double(v.y0), Double(v.y1)] {
                for x0 in [v.x - d * 1.18 + 1, v.x - 1] {
                    if integral.density(x0 + d * 0.2, y - d * 0.22, x0 + d * 0.98, y + d * 0.22) > 0.82 || hollow(x0, y, integral) {
                        best = min(best, x0 - d * 0.6)
                        break search
                    }
                }
            }
        }
        x = from
        whole: while x < best {
            for p in -6...14 where wholeNote(x, s.y(p, space: d), integral) { best = x - d * 0.6; break whole }
            x += 1
        }
        return Int(best == Double(s.x1) ? Double(s.x0) + d * 6 : best)
    }

    /// Sharps or flats between the clef and the notes.
    func keySignature(_ s: Staff, from x0: Double, to x1: Double, _ integral: Integral) -> Int {
        let d = space
        var sharps = 0, flats = 0
        for v in verticals where v.x > x0 && v.x < x1 - d * 0.5 {
            guard Double(v.y0) > s.top - d * 2, Double(v.y1) < s.bottom + d * 2, Double(v.length) < d * 3.6 else { continue }
            // A sharp has a partner stroke just to its right; a flat has a bowl.
            let partner = verticals.contains { $0.x > v.x + d * 0.2 && $0.x < v.x + d * 0.7 && abs(Double($0.y0 - v.y0)) < d }
            let partnerLeft = verticals.contains { $0.x < v.x - d * 0.2 && $0.x > v.x - d * 0.7 && abs(Double($0.y0 - v.y0)) < d }
            if partner { sharps += 1 } else if !partnerLeft {
                let bowl = integral.density(v.x + 1, Double(v.y1) - d * 0.9, v.x + d * 0.8, Double(v.y1))
                if bowl > 0.25 { flats += 1 }
            }
        }
        return sharps > 0 ? min(7, sharps) : -min(7, flats)
    }

    struct ReadItem {
        var x: Double
        var heads: [(Int, Int?)]
        var length: SheetScore.Length
        var dotted: Bool
    }

    func readStaff(_ k: Int, from start: Double, integral: Integral, usedStems: inout Set<Int>) -> [ReadItem] {
        let s = staves[k]
        let d = space
        let headW = d * 1.18
        var items: [ReadItem] = []
        // Whole notes first: their thick sides can look like stems.
        let wholes = wholeNotes(s, from: start, integral)
        items += wholes
        // Stemmed heads.
        for (vi, v) in verticals.enumerated() where v.x > start && v.x < Double(s.x1) {
            if wholes.contains(where: { v.x >= $0.x - 2 && v.x <= $0.x + d * 1.8 && Double(v.y1) > s.top - d * 4 && Double(v.y0) < s.bottom + d * 4 }) { continue }
            guard Double(v.y0) > s.top - d * 7, Double(v.y1) < s.bottom + d * 7, Double(v.length) < d * 8 else { continue }
            var heads: [(pos: Int, x: Double, filled: Bool)] = []
            for p in -8...16 {
                let y = s.y(p, space: d)
                guard y >= Double(v.y0) - d * 0.6 && y <= Double(v.y1) + d * 0.6 else { continue }
                for side in [-1.0, 1.0] {
                    let x0 = side < 0 ? v.x - headW + 1 : v.x - 1
                    let x1 = x0 + headW
                    let inner = integral.density(x0 + d * 0.2, y - d * 0.22, x1 - d * 0.2, y + d * 0.22)
                    let wide = integral.density(x0 - d * 0.9, y - d * 0.2, x1 + d * 0.9, y + d * 0.2)
                    if inner > 0.82 && wide < 0.85 {
                        heads.append((p, x0, true))
                    } else if hollow(x0, y, integral) {
                        heads.append((p, x0, false))
                    }
                }
            }
            // Keep the best position where neighbours overlap (a head spans two positions' bands).
            heads.sort { $0.pos < $1.pos }
            var kept: [(pos: Int, x: Double, filled: Bool)] = []
            for hd in heads {
                if let last = kept.last, hd.pos - last.pos == 1, abs(hd.x - last.x) < d * 0.5 {
                    // Pick the position whose centre is denser.
                    let a = integral.density(last.x + d * 0.2, s.y(last.pos, space: d) - d * 0.12, last.x + headW - d * 0.2, s.y(last.pos, space: d) + d * 0.12)
                    let b = integral.density(hd.x + d * 0.2, s.y(hd.pos, space: d) - d * 0.12, hd.x + headW - d * 0.2, s.y(hd.pos, space: d) + d * 0.12)
                    let ea = edgeBalance(last.x, s.y(last.pos, space: d), integral)
                    let eb = edgeBalance(hd.x, s.y(hd.pos, space: d), integral)
                    if eb + b > ea + a { kept[kept.count - 1] = hd }
                } else if let last = kept.last, last.pos == hd.pos {
                    continue
                } else {
                    kept.append(hd)
                }
            }
            // Heads must sit at an end of the stem.
            kept = kept.filter { hd in
                let y = s.y(hd.pos, space: d)
                let nearTop = abs(y - Double(v.y0)) < d * 0.9
                let nearBottom = abs(y - Double(v.y1)) < d * 0.9
                return nearTop || nearBottom || (y > Double(v.y0) && y < Double(v.y1) && heads.count > 1)
            }
            guard !kept.isEmpty else { continue }
            // Stem direction: heads at the bottom means the stem goes up.
            let headYs = kept.map { s.y($0.pos, space: d) }
            let up = abs((headYs.max() ?? 0) - Double(v.y1)) < abs((headYs.min() ?? 0) - Double(v.y0))
            let tip = up ? Double(v.y0) : Double(v.y1)
            let anyHollow = kept.contains { !$0.filled }
            var length: SheetScore.Length = anyHollow ? .half : .quarter
            if !anyHollow {
                let beams = beamCount(v, tip: tip, up: up, integral)
                length = beams >= 2 ? .sixteenth : (beams == 1 ? .eighth : .quarter)
            }
            let rightEdge = (kept.map(\.x).max() ?? v.x) + headW
            let dotted = kept.contains { hd in dot(after: rightEdge, y: s.y(hd.pos, space: d), onLine: hd.pos % 2 == 0, integral) }
            let heads2 = kept.map { hd -> (Int, Int?) in (hd.pos, accidental(beforeX: hd.x, y: s.y(hd.pos, space: d), integral)) }
            items.append(ReadItem(x: kept.map(\.x).min() ?? v.x, heads: heads2, length: length, dotted: dotted))
            usedStems.insert(vi)
        }
        items += rests(s, from: start, avoiding: items, integral)
        items.sort { $0.x < $1.x }
        // Merge items closer than a head width (e.g. a chord read twice).
        var merged: [ReadItem] = []
        for item in items {
            if let last = merged.last, abs(item.x - last.x) < d * 0.6, !item.heads.isEmpty, !last.heads.isEmpty {
                var m = last
                for hd in item.heads where !m.heads.contains(where: { $0.0 == hd.0 }) { m.heads.append(hd) }
                merged[merged.count - 1] = m
            } else { merged.append(item) }
        }
        return merged
    }

    /// Whole notes (hollow, no stem), single or stacked in chords.
    func wholeNotes(_ s: Staff, from start: Double, _ integral: Integral) -> [ReadItem] {
        let d = space
        var hits: [(x: Double, p: Int)] = []
        var x = start
        while x < Double(s.x1) - d {
            for p in -8...16 where wholeNote(x, s.y(p, space: d), integral) { hits.append((x, p)) }
            x += 1
        }
        // Group hits that are close together into one chord.
        var out: [ReadItem] = []
        var i = 0
        hits.sort { $0.x < $1.x }
        while i < hits.count {
            var j = i
            while j + 1 < hits.count && hits[j + 1].x - hits[i].x < d * 1.0 { j += 1 }
            let group = hits[i...j]
            var count: [Int: Int] = [:]
            for h in group { count[h.p, default: 0] += 1 }
            // Adjacent positions are the same head: keep the stronger.
            var positions: [Int] = []
            for p in count.keys.sorted() {
                if let last = positions.last, p - last == 1 {
                    if count[p]! > count[last]! { positions[positions.count - 1] = p }
                } else { positions.append(p) }
            }
            let left = group.map(\.x).reduce(0, +) / Double(group.count)
            let heads = positions.map { p -> (Int, Int?) in (p, accidental(beforeX: left, y: s.y(p, space: d), integral)) }
            let dotted = positions.contains { dot(after: left + d * 1.7, y: s.y($0, space: d), onLine: $0 % 2 == 0, integral) }
            out.append(ReadItem(x: left, heads: heads, length: .whole, dotted: dotted))
            i = j + 1
        }
        return out
    }

    /// Ink above vs below the centre line of a head candidate: a head centred
    /// on the right position is balanced.
    func edgeBalance(_ x0: Double, _ y: Double, _ integral: Integral) -> Double {
        let d = space
        let up = integral.density(x0 + d * 0.15, y - d * 0.55, x0 + d * 1.0, y - d * 0.3)
        let down = integral.density(x0 + d * 0.15, y + d * 0.3, x0 + d * 1.0, y + d * 0.55)
        return -abs(up - down)
    }

    func hollow(_ x0: Double, _ y: Double, _ integral: Integral) -> Bool {
        let d = space
        let x1 = x0 + d * 1.18
        let centre = integral.density(x0 + d * 0.4, y - d * 0.1, x1 - d * 0.4, y + d * 0.1)
        let ring = integral.density(x0 + d * 0.05, y - d * 0.45, x1 - d * 0.05, y + d * 0.45)
        let top = integral.density(x0 + d * 0.3, y - d * 0.5, x1 - d * 0.3, y - d * 0.3)
        let bottom = integral.density(x0 + d * 0.3, y + d * 0.3, x1 - d * 0.3, y + d * 0.5)
        return centre < 0.3 && ring > 0.3 && ring < 0.75 && top > 0.12 && bottom > 0.12 && top + bottom > 0.7
    }

    func wholeNote(_ x0: Double, _ y: Double, _ integral: Integral) -> Bool {
        let d = space
        let x1 = x0 + d * 1.7
        let centre = integral.density(x0 + d * 0.65, y - d * 0.12, x1 - d * 0.65, y + d * 0.12)
        let left = integral.density(x0 + d * 0.05, y - d * 0.25, x0 + d * 0.5, y + d * 0.25)
        let right = integral.density(x1 - d * 0.5, y - d * 0.25, x1 - d * 0.05, y + d * 0.25)
        let top = integral.density(x0 + d * 0.5, y - d * 0.5, x1 - d * 0.5, y - d * 0.32)
        let bottom = integral.density(x0 + d * 0.5, y + d * 0.32, x1 - d * 0.5, y + d * 0.5)
        let outside = integral.density(x0 - d * 0.6, y - d * 0.2, x0 - d * 0.1, y + d * 0.2)
            + integral.density(x1 + d * 0.1, y - d * 0.2, x1 + d * 0.6, y + d * 0.2)
        return centre < 0.2 && left > 0.55 && right > 0.55 && top > 0.3 && bottom > 0.3 && outside < 0.3
    }

    /// Beams (or flags) at a stem's tip.
    func beamCount(_ v: Vertical, tip: Double, up: Bool, _ integral: Integral) -> Int {
        let d = space
        var best = 0
        for side in [-1.0, 1.0] {
            let x = v.x + side * d * 0.45
            var runs = 0
            var inRun = false
            var run = 0
            let span = Int(d * 2.2)
            for i in 0..<span {
                let y = up ? Int(tip) + i - 1 : Int(tip) - i + 1
                let on = integral.density(x - 1, Double(y), x + 2, Double(y + 1)) > 0.5
                if on { run += 1; inRun = true } else {
                    if inRun && Double(run) >= d * 0.25 { runs += 1 }
                    inRun = false; run = 0
                }
            }
            if inRun && Double(run) >= d * 0.25 { runs += 1 }
            best = max(best, runs)
        }
        // Flags: a curl hanging off the tip on the right.
        if best == 0 {
            let flag = integral.density(v.x + 2, up ? tip : tip - d * 2.4, v.x + d * 0.9, up ? tip + d * 2.4 : tip)
            if flag > 0.22 { best = flag > 0.45 ? 2 : 1 }
        }
        return min(2, best)
    }

    func dot(after x: Double, y: Double, onLine: Bool, _ integral: Integral) -> Bool {
        let d = space
        let ys = onLine ? [y - d * 0.5, y] : [y]
        for cy in ys {
            for dx in stride(from: d * 0.15, through: d * 1.0, by: max(1, d * 0.1)) {
                let cx = x + dx
                let core = integral.density(cx - d * 0.13, cy - d * 0.13, cx + d * 0.13, cy + d * 0.13)
                let ring = integral.density(cx - d * 0.4, cy - d * 0.4, cx + d * 0.4, cy + d * 0.4)
                if core > 0.85 && ring < 0.35 { return true }
            }
        }
        return false
    }

    /// An accidental just left of a head: +1 sharp, -1 flat, 0 natural.
    func accidental(beforeX x: Double, y: Double, _ integral: Integral) -> Int? {
        let d = space
        let strokes = verticals.filter { v in
            v.x < x - d * 0.1 && v.x > x - d * 2.4 && Double(v.length) < d * 3.8 && Double(v.length) > d * 1.6
                && Double(v.y0) < y + d * 0.3 && Double(v.y1) > y - d * 0.3
        }.sorted { $0.x > $1.x }
        guard let right = strokes.first else { return nil }
        // Not a stem of the previous note: those have a head at an end.
        let pair = strokes.dropFirst().first { right.x - $0.x < d * 0.75 && right.x - $0.x > d * 0.2 }
        if let left = pair {
            // Natural: left stroke higher, right stroke lower.
            let offset = Double(right.y0 - left.y0)
            return offset > d * 0.45 ? 0 : 1
        }
        // A flat: one stroke reaching above the head, a bowl at the bottom right.
        let reachesUp = Double(right.y0) < y - d * 1.2 && Double(right.y1) < y + d * 0.9
        let bowl = integral.density(right.x + 1, y - d * 0.4, right.x + d * 0.8, y + d * 0.5)
        if reachesUp && bowl > 0.2 && bowl < 0.8 { return -1 }
        return nil
    }

    func rests(_ s: Staff, from start: Double, avoiding items: [ReadItem], _ integral: Integral) -> [ReadItem] {
        let d = space
        var out: [ReadItem] = []
        var x = start
        let mid = s.y(4, space: d)
        while x < Double(s.x1) - d {
            if items.contains(where: { abs($0.x - x) < d * 1.0 }) { x += 1; continue }
            // Whole rest hangs from line 4; half rest sits on line 3.
            let block = { (y0: Double, y1: Double) -> Bool in
                integral.density(x + d * 0.1, y0, x + d * 1.1, y1) > 0.85
                    && integral.density(x + d * 0.1, y1 + d * 0.15, x + d * 1.1, y1 + d * 0.5) < 0.15
                    && integral.density(x + d * 0.1, y0 - d * 0.5, x + d * 1.1, y0 - d * 0.15) < 0.15
                    && integral.density(x - d * 0.6, y0, x, y1) < 0.2
            }
            if block(s.y(6, space: d) + 1, s.y(6, space: d) + d * 0.45) {
                out.append(ReadItem(x: x, heads: [], length: .whole, dotted: false)); x += d * 1.5; continue
            }
            if block(s.y(4, space: d) - d * 0.45, s.y(4, space: d) - 1) {
                out.append(ReadItem(x: x, heads: [], length: .half, dotted: false)); x += d * 1.5; continue
            }
            // Quarter rest: a tall zig-zag through the middle of the staff, no stem.
            let column = integral.density(x, mid - d * 1.4, x + d * 0.9, mid + d * 1.4)
            let above = integral.density(x, mid - d * 2.2, x + d * 0.9, mid - d * 1.6)
            let below = integral.density(x, mid + d * 1.6, x + d * 0.9, mid + d * 2.2)
            let stemNear = verticals.contains { abs($0.x - x - d * 0.45) < d * 0.6 && Double($0.y0) < mid && Double($0.y1) > mid }
            if column > 0.3 && column < 0.7 && above < 0.1 && below < 0.1 && !stemNear {
                let left = integral.density(x - d * 0.5, mid - d * 1.2, x, mid + d * 1.2)
                let right = integral.density(x + d * 0.9, mid - d * 1.2, x + d * 1.4, mid + d * 1.2)
                if left < 0.08 && right < 0.08 {
                    out.append(ReadItem(x: x, heads: [], length: .quarter, dotted: false)); x += d * 1.2; continue
                }
            }
            x += 1
        }
        return out
    }
}
