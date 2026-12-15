import Foundation

/// The holiday carols collection: every carol in the course in one place,
/// easiest first, open to everyone during the season whatever their level.
public enum Carols {
    public struct Carol: Sendable, Identifiable {
        public let lessonID: String
        /// One line on why it's fun.
        public let hook: String
        public let level: Level
        public var id: String { lessonID }
        public var title: String { LessonLibrary.lesson(lessonID)?.title ?? lessonID }
    }

    public enum Level: String, Sendable, CaseIterable {
        case easy = "Easy", medium = "Getting there", tricky = "Tricky"
    }

    public static let all: [Carol] = [
        Carol(lessonID: "song-jingle-bells-easy", hook: "Five fingers, five notes. Your very first carol.", level: .easy),
        Carol(lessonID: "song-we-wish-you", hook: "Swing it in threes. Great for singing along.", level: .easy),
        Carol(lessonID: "28-jingle-bells", hook: "The chorus with chords in the left hand.", level: .medium),
        Carol(lessonID: "song-hark-herald", hook: "Big leaps, like a trumpet fanfare.", level: .medium),
        Carol(lessonID: "song-deck-the-halls", hook: "Fa-la-la with bouncy dotted rhythms.", level: .medium),
        Carol(lessonID: "song-wenceslas", hook: "A marching tune in G major. Watch the F sharp!", level: .medium),
        Carol(lessonID: "song-carol-of-the-bells", hook: "Ring, ring, ring: one motif all the way through.", level: .tricky),
        Carol(lessonID: "song-joy-to-the-world", hook: "A whole scale, top to bottom.", level: .tricky),
        Carol(lessonID: "song-silent-night", hook: "A gentle lullaby rocking in 6/8.", level: .tricky),
    ]

    /// December, up to Twelfth Night (January 6).
    public static func inSeason(_ date: Date, calendar: Calendar = .current) -> Bool {
        let c = calendar.dateComponents([.month, .day], from: date)
        return c.month == 12 || (c.month == 1 && (c.day ?? 99) <= 6)
    }

    /// The first carol the kid hasn't finished yet, easiest first.
    public static func next(finished: Set<String>) -> Carol? {
        all.first { !finished.contains($0.lessonID) }
    }
}
