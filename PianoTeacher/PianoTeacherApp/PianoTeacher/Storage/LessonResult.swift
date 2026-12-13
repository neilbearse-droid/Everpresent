import Foundation
import SwiftData

/// One finished run through a lesson. Best stars, best accuracy and last
/// played date are worked out from these (see `LessonProgress`).
///
/// Results from before profiles existed have no `profileID` and count for
/// everyone. `mode` is nil (Learn, from phase 2), "play" or "teach".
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
    var profileID: UUID?
    var mode: String?
    /// Play mode tempo: 50, 75 or 100.
    var tempoPercent: Int?
    /// XP earned (teacher lessons; older results have none).
    var xp: Int = 0

    var isPlay: Bool { mode == "play" }

    init(lessonID: String, playedAt: Date, stars: Int, accuracy: Double, wrongAttempts: Int, seconds: Double,
         profileID: UUID? = nil, mode: String? = nil, tempoPercent: Int? = nil, xp: Int = 0) {
        self.xp = xp
        self.profileID = profileID
        self.mode = mode
        self.tempoPercent = tempoPercent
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
