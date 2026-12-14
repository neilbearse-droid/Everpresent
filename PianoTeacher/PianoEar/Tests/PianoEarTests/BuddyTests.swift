import Testing
@testable import PianoLessons

/// The three teachers a kid can choose from.
struct BuddyTests {
    @Test func threeBuddiesWithTheirOwnVoices() {
        #expect(Buddy.allCases.map(\.name) == ["Pip", "Roo", "Clyde"])
        #expect(Buddy.allCases.map(\.species) == ["Songbird", "Kangaroo", "Yeti"])
        for b in Buddy.allCases {
            #expect(b.hello.contains(b.name))
            #expect(!b.pitch.isEmpty && !b.cheer.isEmpty)
        }
    }

    @Test func oldProfilesKeepPip() {
        #expect(Buddy(stored: nil) == .pip)
        #expect(Buddy(stored: "dragon") == .pip)
        #expect(Buddy(stored: "clyde") == .clyde)
    }

    @Test func sharedTextUsesTheKidsBuddy() {
        #expect(ArcadeGame.pipSays.title.buddied(.roo) == "Roo Says")
        #expect(ArcadeGame.pipSays.pitch.buddied(.clyde).hasPrefix("Clyde plays"))
        // No shared text still says "Pip" outright.
        let quests = Quest.Kind.allCases.map { Quest(kind: $0, target: 3, reward: 10).title }
        let badges = Achievements.all.map { $0.title + " " + $0.detail }
        for text in quests + badges + ArcadeGame.allCases.flatMap({ [$0.title, $0.pitch] }) {
            #expect(!text.contains("Pip"), "\(text)")
        }
    }
}
