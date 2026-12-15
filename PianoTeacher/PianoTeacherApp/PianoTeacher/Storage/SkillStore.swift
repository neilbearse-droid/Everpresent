import Foundation
import PianoLessons

/// Each player's note-by-note practice history for the Pattern Coach.
/// Kept as a small JSON file per player on this iPad, never uploaded.
enum SkillStore {
    /// Plenty for three weeks of daily practice; older attempts fade out of
    /// the model anyway.
    static let cap = 3000

    private static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = base.appending(path: "SkillCoach", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func file(_ profileID: UUID?) -> URL {
        folder.appending(path: "\(profileID?.uuidString ?? "none").json")
    }

    static func load(_ profileID: UUID?) -> [SkillAttempt] {
        guard let data = try? Data(contentsOf: file(profileID)) else { return [] }
        return (try? JSONDecoder().decode([SkillAttempt].self, from: data)) ?? []
    }

    static func append(_ attempts: [SkillAttempt], for profileID: UUID?) {
        guard !attempts.isEmpty else { return }
        var all = load(profileID) + attempts
        if all.count > cap { all.removeFirst(all.count - cap) }
        if let data = try? JSONEncoder().encode(all) {
            try? data.write(to: file(profileID), options: .atomic)
        }
    }

    /// Today's coach drill for the player's weakest skill, if there is one.
    static func todaysDrill(_ profileID: UUID?, now: Date = Date()) -> (state: SkillState, lessonID: String)? {
        let attempts = load(profileID)
        guard let top = SkillCoach.focus(attempts, now: now, limit: 1).first else { return nil }
        let key = top.skill == .keySignature ? SkillCoach.usualKey(for: top.skill, in: attempts) : 0
        return (top, SkillCoach.id(top.skill, key: key, day: Studio.dayKey(now, calendar: .current)))
    }
}
