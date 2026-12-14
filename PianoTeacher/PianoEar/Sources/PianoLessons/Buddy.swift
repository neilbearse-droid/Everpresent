import Foundation

/// The teacher each kid chooses when they make their profile. All three
/// teach exactly the same course; they differ in look and voice.
/// Original characters, drawn in SwiftUI shapes (no artwork to license).
public enum Buddy: String, CaseIterable, Sendable, Identifiable, Codable {
    /// A round little songbird who hums all day.
    case pip
    /// A kangaroo with bouncy rhythm and a pouch full of notes.
    case roo
    /// A gentle yeti from the snowy mountains with very big, very careful hands.
    case clyde

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .pip: "Pip"
        case .roo: "Roo"
        case .clyde: "Clyde"
        }
    }

    public var species: String {
        switch self {
        case .pip: "Songbird"
        case .roo: "Kangaroo"
        case .clyde: "Yeti"
        }
    }

    /// One line for the character picker.
    public var pitch: String {
        switch self {
        case .pip: "Hums all day and never misses a high note."
        case .roo: "All about rhythm. Keeps spare notes in the pouch."
        case .clyde: "From the snowy mountains. Huge hands, gentle touch."
        }
    }

    /// What they say when picked.
    public var hello: String {
        switch self {
        case .pip: "Tweet! I'm Pip. Let's make some music!"
        case .roo: "G'day! I'm Roo. Ready to bounce to the beat?"
        case .clyde: "Hey there, I'm Clyde. Let's warm up those fingers!"
        }
    }

    /// Their own way of cheering, mixed into the usual praise.
    public var cheer: String {
        switch self {
        case .pip: "Tweet-tastic!"
        case .roo: "Bonzer! That was hopping good!"
        case .clyde: "Yeti-licious!"
        }
    }

    /// For profiles saved before buddies existed, or unknown values.
    public init(stored: String?) { self = stored.flatMap(Buddy.init(rawValue:)) ?? .pip }
}

extension String {
    /// Swaps the "{buddy}" placeholder in shared text (quests, badges,
    /// arcade titles) for the player's teacher's name.
    public func buddied(_ buddy: Buddy) -> String {
        replacingOccurrences(of: "{buddy}", with: buddy.name)
    }
}
