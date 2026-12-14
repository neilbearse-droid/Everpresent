import Testing
@testable import PianoLessons

struct VoiceMatchTests {
    @Test func buttonWordsMatchHoweverTheyAreWritten() {
        #expect(VoiceMatch.words("Let's go!") == ["lets", "go"])
        #expect(VoiceMatch.words("Let\u{2019}s GO") == ["lets", "go"])
        #expect(VoiceMatch.match("lets go", labels: ["Let's go!"]) == "Let's go!")
        #expect(VoiceMatch.match("OK I'm ready let's go", labels: ["Let's go!"]) == "Let's go!")
        #expect(VoiceMatch.match("Got it", labels: ["Hear it", "Got it"]) == "Got it")
    }

    @Test func longestButtonWins() {
        let labels = ["Again", "Hear it again", "Next lesson", "Back to path"]
        #expect(VoiceMatch.match("hear it again", labels: labels) == "Hear it again")
        #expect(VoiceMatch.match("again", labels: labels) == "Again")
        #expect(VoiceMatch.match("next lesson please", labels: labels) == "Next lesson")
    }

    @Test func chatterDoesNotPressAnything() {
        let labels = ["Let's go!", "Next lesson", "Got it"]
        #expect(VoiceMatch.match("", labels: labels) == nil)
        #expect(VoiceMatch.match("what's for dinner", labels: labels) == nil)
        #expect(VoiceMatch.match("next time", labels: labels) == nil)
        // Only the last few words count, so an old phrase does not fire again.
        #expect(VoiceMatch.match("lets go and then we played a whole lot of piano", labels: labels) == nil)
        // Emoji-only labels are ignored.
        #expect(VoiceMatch.match("go", labels: ["🎉"]) == nil)
    }
}
