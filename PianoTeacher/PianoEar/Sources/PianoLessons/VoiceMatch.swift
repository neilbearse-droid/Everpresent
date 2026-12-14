import Foundation

/// Voice buttons: a kid with both hands on the keys says a button's words
/// ("Let's go!", "Next lesson") instead of reaching for the screen. Speech
/// recognition hands us a running transcript; this decides which on-screen
/// button, if any, it just asked for. Pure logic, tested without audio.
public enum VoiceMatch {
    /// Lower-case words, with apostrophes and punctuation dropped:
    /// "Let's go!" → ["lets", "go"].
    public static func words(_ text: String) -> [String] {
        text.lowercased()
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "\u{2019}", with: "")
            .components(separatedBy: CharacterSet.letters.inverted)
            .filter { !$0.isEmpty }
    }

    /// The label whose words were said among the last `lastWords` words of
    /// `transcript`. When several match ("Again" inside "Play it again"),
    /// the longest wins. nil when no button was asked for.
    public static func match(_ transcript: String, labels: [String], lastWords: Int = 6) -> String? {
        let said = Array(words(transcript).suffix(lastWords))
        guard !said.isEmpty else { return nil }
        let candidates = labels
            .map { (label: $0, words: words($0)) }
            .filter { !$0.words.isEmpty }
            .sorted { $0.words.count > $1.words.count }
        for c in candidates where contains(said, c.words) {
            return c.label
        }
        return nil
    }

    private static func contains(_ said: [String], _ phrase: [String]) -> Bool {
        guard phrase.count <= said.count else { return false }
        for start in 0...(said.count - phrase.count) where Array(said[start..<(start + phrase.count)]) == phrase {
            return true
        }
        return false
    }
}
