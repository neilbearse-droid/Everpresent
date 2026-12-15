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
            guard let yesterday = dayBefore(day, calendar) else { return 0 }
            day = yesterday
        }
        var count = 0
        while practised(day) {
            count += 1
            guard let previous = dayBefore(day, calendar) else { break }
            day = previous
        }
        return count
    }

    /// The longest run of practice days ever. Streak badges use this, so a
    /// badge, once earned, stays earned after a day off.
    public static func longestStreak(_ byDay: [Date: Double], calendar: Calendar = .current) -> Int {
        let days = Set(byDay.filter { $0.value >= minimumSecondsForStreak }.keys.map { calendar.startOfDay(for: $0) })
        var best = 0
        for day in days {
            // Only count from the first day of each run.
            if let before = dayBefore(day, calendar), days.contains(before) { continue }
            var run = 0
            var d: Date? = day
            while let current = d, days.contains(current) {
                run += 1
                d = calendar.date(byAdding: .day, value: 1, to: current).map { calendar.startOfDay(for: $0) }
            }
            best = max(best, run)
        }
        return best
    }

    /// The start of the previous calendar day. Going back from the day's start
    /// keeps working on days where clocks change at midnight.
    private static func dayBefore(_ day: Date, _ calendar: Calendar) -> Date? {
        calendar.date(byAdding: .day, value: -1, to: day).map { calendar.startOfDay(for: $0) }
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
