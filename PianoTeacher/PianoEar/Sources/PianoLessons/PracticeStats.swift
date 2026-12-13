import Foundation

/// Streaks and minutes per day, worked out from logged practice time.
/// Pure functions so they are tested without the app's storage.
public enum PracticeStats {
    /// A day counts towards the streak once this much practice is logged.
    public static let minimumSecondsForStreak: Double = 60

    /// Seconds practised per calendar day (keyed by the day's start).
    public static func secondsByDay(_ entries: [(date: Date, seconds: Double)], calendar: Calendar = .current) -> [Date: Double] {
        var out: [Date: Double] = [:]
        for e in entries { out[calendar.startOfDay(for: e.date), default: 0] += e.seconds }
        return out
    }

    /// Days in a row with practice, ending today, or yesterday if today has
    /// none yet (so the streak does not look broken first thing in the
    /// morning).
    public static func streak(_ byDay: [Date: Double], today: Date = Date(), calendar: Calendar = .current) -> Int {
        func practised(_ day: Date) -> Bool { (byDay[day] ?? 0) >= minimumSecondsForStreak }
        var day = calendar.startOfDay(for: today)
        if !practised(day) {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: day) else { return 0 }
            day = yesterday
        }
        var count = 0
        while practised(day) {
            count += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        return count
    }

    /// Minutes for each of the last `days` days, oldest first, ending today.
    public static func recentMinutes(_ byDay: [Date: Double], days: Int = 28, today: Date = Date(), calendar: Calendar = .current) -> [(day: Date, minutes: Double)] {
        let start = calendar.startOfDay(for: today)
        return (0..<days).reversed().compactMap { back in
            guard let day = calendar.date(byAdding: .day, value: -back, to: start) else { return nil }
            return (day, (byDay[day] ?? 0) / 60)
        }
    }
}
