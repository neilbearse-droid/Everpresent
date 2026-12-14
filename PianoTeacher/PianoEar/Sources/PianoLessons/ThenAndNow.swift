import Foundation

// Then & Now: recordings of a kid playing a piece, so they can hear how far
// they've come. Pure rules; the app stores the audio.
//
// A recorded take is also saved as a result with mode "take" and lesson id
// "take:<piece>", which is how badges and XP see it.

public enum ThenAndNow {
    public static let prefix = "take:"
    /// Longest take, in seconds.
    public static let maxSeconds = 150.0
    public static let xp = 10
    /// Days between a "then" and a "now" take before it feels like a story.
    public static let storyDays = 14

    public static func takeID(_ pieceID: String) -> String { prefix + pieceID }
    public static func pieceID(fromTake id: String) -> String? {
        id.hasPrefix(prefix) ? String(id.dropFirst(prefix.count)) : nil
    }

    /// One recording, as the rules see it.
    public struct TakeInfo: Sendable, Equatable {
        public var pieceID: String
        public var date: Date
        public init(pieceID: String, date: Date) {
            self.pieceID = pieceID
            self.date = date
        }
    }

    /// A piece's first and latest takes.
    public struct Pair: Sendable, Equatable {
        public var pieceID: String
        public var then: TakeInfo
        public var now: TakeInfo
        public var days: Int {
            Calendar.current.dateComponents([.day], from: then.date, to: now.date).day ?? 0
        }
    }

    /// Pieces with at least two takes on different days, longest gap first.
    public static func pairs(_ takes: [TakeInfo]) -> [Pair] {
        Dictionary(grouping: takes, by: \.pieceID).compactMap { piece, list in
            let sorted = list.sorted { $0.date < $1.date }
            guard let first = sorted.first, let last = sorted.last,
                  !Calendar.current.isDate(first.date, inSameDayAs: last.date) else { return nil }
            return Pair(pieceID: piece, then: first, now: last)
        }
        .sorted { $0.days > $1.days }
    }

    /// What to record next, and why. Prefers a "now" take of a piece whose
    /// "then" is old enough to show progress, then a "Day 1" take of a piece
    /// the kid has just started.
    public static func suggestion(records: [PlayRecord], takes: [TakeInfo], today: Date = Date())
        -> (pieceID: String, reason: String)? {
        let cal = Calendar.current
        let pieces = Set(records.compactMap { r -> String? in
            guard r.stars > 0, let l = LessonLibrary.lesson(r.lessonID), l.kind == .song, !l.id.contains(":") else { return nil }
            return l.id
        })
        let byPiece = Dictionary(grouping: takes, by: \.pieceID)
        // An old "then" waiting for its "now".
        for (piece, list) in byPiece.sorted(by: { $0.key < $1.key }) {
            let dates = list.map(\.date).sorted()
            guard let last = dates.last, let first = dates.first else { continue }
            let since = cal.dateComponents([.day], from: last, to: today).day ?? 0
            if since >= storyDays, cal.dateComponents([.day], from: first, to: today).day ?? 0 >= storyDays {
                let title = LessonLibrary.lesson(piece)?.title ?? piece
                return (piece, "You recorded \(title) \(since) days ago. Record it again and hear how much you've grown!")
            }
        }
        // A piece just started, with no takes yet: capture Day 1.
        let fresh = records
            .filter { r in pieces.contains(r.lessonID) && byPiece[r.lessonID] == nil }
            .sorted { $0.date > $1.date }
        if let r = fresh.first, let title = LessonLibrary.lesson(r.lessonID)?.title {
            return (r.lessonID, "Record \(title) now, even if it's wobbly. In a few weeks you'll love hearing the difference.")
        }
        return nil
    }

    /// What the buddy says when a "then" and "now" are played side by side.
    public static func reaction(days: Int) -> String {
        switch days {
        case ..<7: "Even a few days makes a difference. Can you hear it?"
        case 7..<30: "\(days) days of practice, right there. Listen to how much smoother it is!"
        default: "That's \(days) days of you getting better. Be proud of that!"
        }
    }
}
