import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

// MusicXML import: turns a piece a real teacher handed out (scanned with a
// sheet-music scanning app, or exported from notation software) into a
// lesson the ear can check.
//
// The app's lessons are simpler than real sheet music, so the importer
// simplifies on the way in, and says what it changed:
// - Every voice in a hand is merged into one line of notes and chords
//   (what matters for checking is which keys go down when).
// - Tied notes are struck once; the held part becomes silence on the staff.
// - Timing is rounded to sixteenth notes (triplets are straightened).
// - Notes outside C2 to C7 are left out (the ear does not cover them).
// - Repeats are played once; grace notes are skipped.
//
// The file stays on the iPad. Pieces from a teacher are often under
// copyright, so they are never bundled or committed.

public enum MusicXMLImport {
    public struct Result: Sendable {
        public var lesson: Lesson
        /// Plain-language notes on what was simplified.
        public var notes: [String]
    }

    public enum Failure: Error, LocalizedError, Equatable {
        case notMusicXML
        case noNotes
        case broken(String)

        public var errorDescription: String? {
            switch self {
            case .notMusicXML: "That file isn't MusicXML. Export the piece as MusicXML (.musicxml or .mxl) and try again."
            case .noNotes: "I couldn't find any notes in that file."
            case .broken(let why): "That file couldn't be read: \(why)"
            }
        }
    }

    /// Reads uncompressed MusicXML (`.musicxml` / `.xml`). For `.mxl`, unzip
    /// first (the app does this) and pass the score file.
    public static func lesson(from data: Data, id: String, fallbackTitle: String) throws -> Result {
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        parser.shouldResolveExternalEntities = false
        if !parser.parse() && !reader.sawScore {
            throw Failure.notMusicXML
        }
        guard reader.sawScore else { throw Failure.notMusicXML }
        guard !reader.timewise else {
            throw Failure.broken("it's saved in the \u{201C}timewise\u{201D} layout. Export it again as ordinary (partwise) MusicXML")
        }
        return try build(reader, id: id, fallbackTitle: fallbackTitle)
    }

    // MARK: - Reading

    struct RawNote {
        var part: Int
        var staff: Int
        var start: Double       // beats from the start (before the pickup shift)
        var duration: Double
        var midi: Int?          // nil for a rest
        var tieStop: Bool
        var finger: Int?
    }

    final class Reader: NSObject, XMLParserDelegate {
        var sawScore = false
        /// The rare measure-by-measure layout, which this reader doesn't handle.
        var timewise = false
        var title: String?
        var movementTitle: String?
        var fifths: Int?
        var beats: Int?
        var beatType: Int?
        var tempo: Double?
        var hasRepeats = false
        var hadGrace = false
        var hadTriplets = false
        var notes: [RawNote] = []
        var stavesPerPart: [Int: Int] = [:]
        /// Length of each part's first bar (to spot a pickup).
        var firstBarLength: [Int: Double] = [:]
        var pieceEnd: Double = 0

        // Position.
        private var part = -1
        private var divisions = 1.0
        private var cursor = 0.0
        private var measureStart = 0.0
        private var measureMax = 0.0
        private var measureIndex = 0
        private var lastStart = 0.0

        // The element being read.
        private var path: [String] = []
        private var text = ""
        private var inNote = false
        private var isChord = false, isRest = false, isGrace = false, isCue = false
        private var step = "", alter = 0.0, octave = 4
        private var noteDuration = 0.0, staff = 1
        private var tieStart = false, tieStop = false
        private var finger: Int?
        private var moveDuration = 0.0

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            path.append(name)
            text = ""
            switch name {
            case "score-partwise": sawScore = true
            case "score-timewise": sawScore = true; timewise = true
            case "part" where path.count == 2:
                part += 1
                divisions = 1; cursor = 0; measureStart = 0; measureMax = 0; measureIndex = 0
            case "measure":
                measureMax = 0
                cursor = measureStart
            case "note":
                inNote = true
                isChord = false; isRest = false; isGrace = false; isCue = false
                step = ""; alter = 0; octave = 4; noteDuration = 0; staff = 1
                tieStart = false; tieStop = false; finger = nil
            case "chord" where inNote: isChord = true
            case "rest" where inNote: isRest = true
            case "grace" where inNote: isGrace = true
            case "cue" where inNote: isCue = true
            case "tie" where inNote:
                if attributes["type"] == "start" { tieStart = true }
                if attributes["type"] == "stop" { tieStop = true }
            case "time-modification": hadTriplets = true
            case "backup", "forward": moveDuration = 0
            case "repeat": hasRepeats = true
            case "sound":
                if tempo == nil, let t = attributes["tempo"], let v = Double(t), v > 0 { tempo = v }
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let parent = path.count >= 2 ? path[path.count - 2] : ""
            switch name {
            case "work-title": if title == nil, !value.isEmpty { title = value }
            case "movement-title": if movementTitle == nil, !value.isEmpty { movementTitle = value }
            case "divisions": if let d = Double(value), d > 0 { divisions = d }
            case "fifths": if fifths == nil { fifths = Int(value) }
            case "beats": if beats == nil { beats = Int(value) }
            case "beat-type": if beatType == nil { beatType = Int(value) }
            case "staves": if let s = Int(value) { stavesPerPart[part] = max(stavesPerPart[part] ?? 1, s) }
            case "per-minute": if tempo == nil, let v = Double(value), v > 0 { tempo = v }
            case "step" where inNote: step = value
            case "alter" where inNote: alter = Double(value) ?? 0
            case "octave" where inNote: octave = Int(value) ?? 4
            case "staff" where inNote: staff = Int(value) ?? 1
            case "fingering" where inNote:
                // "3" or "3-1" (substitution): keep the first number.
                if finger == nil, let f = Int(value.prefix(while: { $0.isNumber })), (1...5).contains(f) { finger = f }
            case "duration":
                let beatsValue = (Double(value) ?? 0) / divisions
                if parent == "note" { noteDuration = beatsValue }
                if parent == "backup" || parent == "forward" { moveDuration = beatsValue }
            case "backup": cursor -= moveDuration
            case "forward":
                cursor += moveDuration
                measureMax = max(measureMax, cursor - measureStart)
            case "note":
                inNote = false
                if isGrace { hadGrace = true; break }
                let start = isChord ? lastStart : cursor
                if !isChord { cursor += noteDuration; lastStart = start }
                // Cue notes aren't played, but they do take up time in the bar.
                if isCue { measureMax = max(measureMax, cursor - measureStart); break }
                measureMax = max(measureMax, cursor - measureStart)
                var midi: Int?
                if !isRest, let letter = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11][step] {
                    midi = (octave + 1) * 12 + letter + Int(alter.rounded())
                }
                notes.append(RawNote(part: part, staff: staff, start: start, duration: noteDuration,
                                     midi: midi, tieStop: tieStop, finger: finger))
            case "measure":
                if measureIndex == 0 { firstBarLength[part] = measureMax }
                measureIndex += 1
                measureStart += measureMax
                cursor = measureStart
                pieceEnd = max(pieceEnd, measureStart)
            default: break
            }
            path.removeLast()
            text = ""
        }
    }

    // MARK: - Building the lesson

    static let grid = 0.25
    static let range = 36...96

    static func build(_ r: Reader, id: String, fallbackTitle: String) throws -> Result {
        var remarks: [String] = []
        var timeSignature = [r.beats ?? 4, r.beatType ?? 4]
        if timeSignature[0] < 1 || timeSignature[0] > 12 || ![2, 4, 8].contains(timeSignature[1]) {
            remarks.append("The time signature \(timeSignature[0])/\(timeSignature[1]) isn't supported, so it's shown as 4/4.")
            timeSignature = [4, 4]
        }
        let barBeats = Double(timeSignature[0]) * 4 / Double(timeSignature[1])

        // Which notes go to which hand.
        let pianoPart = r.stavesPerPart.filter { $0.value >= 2 }.keys.min()
        func hand(of n: RawNote) -> Hand? {
            if let p = pianoPart {
                guard n.part == p else { return nil }
                return n.staff >= 2 ? .left : .right
            }
            switch n.part { case 0: return .right; case 1: return .left; default: return nil }
        }
        var byHand: [Hand: [RawNote]] = [:]
        for n in r.notes { if let h = hand(of: n) { byHand[h, default: []].append(n) } }
        // One staff only, and it sits low: it's for the left hand.
        if pianoPart == nil, byHand[.left] == nil, let right = byHand[.right] {
            let pitches = right.compactMap(\.midi)
            if !pitches.isEmpty, Double(pitches.reduce(0, +)) / Double(pitches.count) < 57 {
                byHand = [.left: right]
            }
        }
        let keptParts = pianoPart.map { [$0] } ?? [0, 1]
        if r.notes.contains(where: { !keptParts.contains($0.part) }) {
            remarks.append("Only the piano part was kept.")
        }

        // A pickup bar: shift everything so the pickup ends on a bar line.
        let firstBar = pianoPart.flatMap { r.firstBarLength[$0] } ?? r.firstBarLength[0] ?? barBeats
        let shift = firstBar > 0 && firstBar < barBeats - 1e-9 ? barBeats - firstBar : 0
        let end = r.pieceEnd + shift

        var events: [LessonEvent] = []
        var dropped = 0
        var collided = false
        for h in [Hand.right, .left] {
            guard let raw = byHand[h] else { continue }
            // Onsets on a sixteenth grid, every voice merged.
            struct Onset { var notes: [Int: Int?] = [:]; var end = 0.0 }
            var onsets: [Double: Onset] = [:]
            for n in raw {
                guard let midi = n.midi, !n.tieStop else { continue }
                guard range.contains(midi) else { dropped += 1; continue }
                let s = ((n.start + shift) / grid).rounded() * grid
                let e = max(s + grid, ((n.start + shift + n.duration) / grid).rounded() * grid)
                var o = onsets[s] ?? Onset()
                if o.notes[midi] == nil { o.notes[midi] = n.finger }
                o.end = max(o.end, e)
                onsets[s] = o
            }
            if onsets.isEmpty { continue }
            if r.hadTriplets { collided = true }
            let times = onsets.keys.sorted()
            var line: [LessonEvent] = []
            for (k, t) in times.enumerated() {
                let o = onsets[t]!
                let next = k + 1 < times.count ? times[k + 1] : .infinity
                let pitches = o.notes.keys.sorted()
                let fingers = pitches.compactMap { o.notes[$0] ?? nil }
                line.append(LessonEvent(beat: t, duration: min(o.end, next) - t, notes: pitches, hand: h,
                                        fingers: fingers.count == pitches.count ? fingers : nil))
            }
            events += fillBars(line, hand: h, barBeats: barBeats, end: end)
        }
        guard events.contains(where: { !$0.isRest }) else { throw Failure.noNotes }

        if dropped > 0 { remarks.append("\(dropped) very high or very low note\(dropped == 1 ? " was" : "s were") left out (the ear listens from C2 to C7).") }
        if collided { remarks.append("Triplets were straightened to the nearest sixteenth note.") }
        if r.hasRepeats { remarks.append("Repeats are played once.") }
        if r.hadGrace { remarks.append("Grace notes were skipped.") }
        if r.notes.contains(where: \.tieStop) { remarks.append("Tied notes are played once; the held part shows as a rest.") }

        let hands: Hand = Set(events.filter { !$0.isRest }.map(\.hand)).count > 1 ? .both
            : (events.first { !$0.isRest }?.hand ?? .right)
        let name = (r.title ?? r.movementTitle).flatMap { $0.isEmpty ? nil : $0 } ?? fallbackTitle
        let lesson = Lesson(id: id, title: name, summary: "Your own piece", order: 10_000,
                            tempo: min(160, max(40, (r.tempo ?? 80).rounded())),
                            timeSignature: timeSignature,
                            keySignature: max(-7, min(7, r.fifths ?? 0)),
                            hands: hands, events: events.sorted { ($0.beat, $0.hand.rawValue) < ($1.beat, $1.hand.rawValue) },
                            kind: .song, concept: nil)
        let problems = lesson.problems()
        if !problems.isEmpty { throw Failure.broken(problems.prefix(3).joined(separator: "; ")) }
        return Result(lesson: lesson, notes: remarks)
    }

    /// Lays one hand's notes into full bars: clips notes at bar lines, fills
    /// gaps with rests, and splits everything into lengths that can be drawn.
    static func fillBars(_ line: [LessonEvent], hand: Hand, barBeats: Double, end: Double) -> [LessonEvent] {
        let lastNote = line.map { $0.beat + $0.duration }.max() ?? 0
        let bars = max(1, Int((max(end, lastNote) / barBeats - 1e-9).rounded(.up)))
        var out: [LessonEvent] = []
        var i = 0
        for bar in 0..<bars {
            let barStart = Double(bar) * barBeats, barEnd = barStart + barBeats
            var t = barStart
            while t < barEnd - 1e-9 {
                // Skip notes that start before t (overlaps after rounding).
                while i < line.count && line[i].beat < t - 1e-9 { i += 1 }
                if i < line.count && abs(line[i].beat - t) < 1e-9 {
                    var e = line[i]; i += 1
                    let length = min(e.duration, barEnd - t)
                    let head = largestDrawable(atMost: length)
                    e.duration = head
                    out.append(e)
                    t += head
                } else {
                    let next = i < line.count ? min(line[i].beat, barEnd) : barEnd
                    let gap = next - t
                    let piece = largestDrawable(atMost: gap)
                    out.append(LessonEvent(beat: t, duration: piece, notes: [], hand: hand))
                    t += piece
                }
            }
        }
        return out
    }

    static func largestDrawable(atMost d: Double) -> Double {
        let options: [Double] = [4, 3, 2, 1.5, 1, 0.75, 0.5, 0.375, 0.25]
        return options.first { $0 <= d + 1e-9 } ?? 0.25
    }
}

// MARK: - Pieces the family imported

/// Pieces imported on this iPad. The app fills this at launch so the rest of
/// the code can look them up by id like any other lesson.
public final class MyPieces: @unchecked Sendable {
    public static let shared = MyPieces()
    private let lock = NSLock()
    private var pieces: [String: Lesson] = [:]

    public static let idPrefix = "my-"

    public func set(_ lessons: [Lesson]) {
        lock.lock(); defer { lock.unlock() }
        pieces = Dictionary(lessons.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }
    public func add(_ lesson: Lesson) {
        lock.lock(); defer { lock.unlock() }
        pieces[lesson.id] = lesson
    }
    public func remove(_ id: String) {
        lock.lock(); defer { lock.unlock() }
        pieces[id] = nil
    }
    public func lesson(_ id: String) -> Lesson? {
        lock.lock(); defer { lock.unlock() }
        return pieces[id]
    }
    public var all: [Lesson] {
        lock.lock(); defer { lock.unlock() }
        return pieces.values.sorted { $0.title < $1.title }
    }
}
