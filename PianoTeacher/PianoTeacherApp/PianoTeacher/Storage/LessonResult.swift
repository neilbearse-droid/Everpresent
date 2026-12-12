import Foundation
import SwiftData

/// One finished run through a lesson. Best stars, best accuracy and last
/// played date are worked out from these (see `LessonProgress`).
///
/// Profiles arrive in phase 4; until then every result belongs to the
/// family. `profileName` is already here so old results can be assigned.
@Model
final class LessonResult {
    var lessonID: String
    var playedAt: Date
    var stars: Int
    /// Share of steps played right first time, 0...1.
    var accuracy: Double
    var wrongAttempts: Int
    var seconds: Double
    var profileName: String?

    init(lessonID: String, playedAt: Date, stars: Int, accuracy: Double, wrongAttempts: Int, seconds: Double) {
        self.lessonID = lessonID
        self.playedAt = playedAt
        self.stars = stars
        self.accuracy = accuracy
        self.wrongAttempts = wrongAttempts
        self.seconds = seconds
    }
}

/// Summary of all results for one lesson.
struct LessonProgress {
    var bestStars = 0
    var bestAccuracy = 0.0
    var lastPlayed: Date?
    var plays = 0

    static func byLesson(_ results: [LessonResult]) -> [String: LessonProgress] {
        var out: [String: LessonProgress] = [:]
        for r in results {
            var p = out[r.lessonID] ?? LessonProgress()
            p.bestStars = max(p.bestStars, r.stars)
            p.bestAccuracy = max(p.bestAccuracy, r.accuracy)
            p.lastPlayed = max(p.lastPlayed ?? .distantPast, r.playedAt)
            p.plays += 1
            out[r.lessonID] = p
        }
        return out
    }
}
