import PianoLessons
import Foundation
import SwiftData
import SwiftUI

/// A kid who plays. Just a name and a colour: no passwords.
@Model
final class Profile {
    var profileID: UUID
    var name: String
    var colorName: String
    var createdAt: Date
    /// Which teacher they chose (`Buddy` raw value). Older profiles: Pip.
    var buddyID: String = "pip"

    init(name: String, color: ProfileColor, buddy: Buddy = .pip) {
        self.profileID = UUID()
        self.name = name
        self.colorName = color.rawValue
        self.createdAt = Date()
        self.buddyID = buddy.rawValue
    }

    var color: Color { (ProfileColor(rawValue: colorName) ?? .blue).color }
    var buddy: Buddy { Buddy(stored: buddyID) }
}

enum ProfileColor: String, CaseIterable, Identifiable {
    case blue, green, orange, purple, pink, teal
    var id: String { rawValue }
    var color: Color {
        switch self {
        case .blue: .blue
        case .green: .green
        case .orange: .orange
        case .purple: .purple
        case .pink: .pink
        case .teal: .teal
        }
    }
}

/// Time spent on a listening screen: one row per stint.
@Model
final class PracticeLog {
    var profileID: UUID?
    var date: Date
    var seconds: Double
    /// "learn", "play", "findTheNote" or "freePlay".
    var activity: String

    init(profileID: UUID?, date: Date, seconds: Double, activity: String) {
        self.profileID = profileID
        self.date = date
        self.seconds = seconds
        self.activity = activity
    }
}

/// Who is playing right now. Remembered between launches.
@MainActor
@Observable
final class PlayerState {
    var currentID: UUID? {
        didSet {
            UserDefaults.standard.set(currentID?.uuidString, forKey: "currentProfileID")
            outfit = Self.loadOutfit(for: currentID)
        }
    }
    /// What Pip wears for this player (see `Wardrobe`).
    var outfit = PipOutfit() {
        didSet {
            guard let data = try? JSONEncoder().encode(outfit) else { return }
            UserDefaults.standard.set(data, forKey: Self.outfitKey(currentID))
        }
    }

    private static func outfitKey(_ id: UUID?) -> String { "pipOutfit-\(id?.uuidString ?? "none")" }

    private static func loadOutfit(for id: UUID?) -> PipOutfit {
        guard let data = UserDefaults.standard.data(forKey: outfitKey(id)),
              let outfit = try? JSONDecoder().decode(PipOutfit.self, from: data) else { return PipOutfit() }
        return outfit
    }
    /// The current player's colour; every screen's background is tinted with it.
    var tint: Color = .blue
    var name: String?
    /// The current player's teacher.
    var buddy: Buddy = .pip
    /// Piano Partners: who's playing the duet with the current player.
    var partner: DuetPartner?

    init() {
        currentID = UserDefaults.standard.string(forKey: "currentProfileID").flatMap(UUID.init(uuidString:))
        outfit = Self.loadOutfit(for: currentID)
    }

    /// Results belong to the current player. Results saved before profiles
    /// existed (no profile) count for everyone.
    func owns(_ id: UUID?) -> Bool { id == nil || id == currentID }
}

/// Logs the time a screen is open (and the app is in front) as practice
/// for the current player. A stint is capped at 30 minutes, so an iPad
/// left on the music stand does not inflate the numbers.
struct CountsAsPractice: ViewModifier {
    let activity: String
    @Environment(\.modelContext) private var modelContext
    @Environment(PlayerState.self) private var player
    @Environment(\.scenePhase) private var scenePhase
    @State private var since: Date?

    func body(content: Content) -> some View {
        content
            .onAppear { since = Date() }
            .onDisappear { flush() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { since = since ?? Date() } else { flush() }
            }
    }

    private func flush() {
        guard let start = since else { return }
        since = nil
        let seconds = min(Date().timeIntervalSince(start), 30 * 60)
        guard seconds >= 5 else { return }
        modelContext.insert(PracticeLog(profileID: player.currentID, date: start, seconds: seconds, activity: activity))
        try? modelContext.save()
    }
}

extension View {
    func countsAsPractice(_ activity: String) -> some View { modifier(CountsAsPractice(activity: activity)) }
}

/// The other player in a duet: another profile, or a grown-up.
struct DuetPartner: Equatable {
    var profileID: UUID?
    var name: String
    var tint: Color
    /// Whether the current player takes the top part.
    var meOnTop = true
}
