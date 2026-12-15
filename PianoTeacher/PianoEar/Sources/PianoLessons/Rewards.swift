import Foundation

// Rewards: things to collect for Pip, and a treasure chest at the end of
// each unit. Pure logic; the app draws them.

/// Where on Pip an item goes. Pip wears one item per slot.
public enum OutfitSlot: String, Codable, Sendable, CaseIterable {
    case head, eyes, neck
}

/// One thing Pip can wear, unlocked by the player's lifetime XP.
public struct WardrobeItem: Sendable, Identifiable, Equatable {
    public var id: String
    public var name: String
    public var slot: OutfitSlot
    /// Lifetime XP needed.
    public var xp: Int
}

public enum Wardrobe {
    /// In unlock order. Spaced so a new item arrives every few lessons at
    /// first, then a little less often.
    public static let items: [WardrobeItem] = [
        WardrobeItem(id: "bowtie", name: "Bow Tie", slot: .neck, xp: 40),
        WardrobeItem(id: "headphones", name: "Headphones", slot: .head, xp: 120),
        WardrobeItem(id: "sunglasses", name: "Cool Shades", slot: .eyes, xp: 220),
        WardrobeItem(id: "partyhat", name: "Party Hat", slot: .head, xp: 350),
        WardrobeItem(id: "scarf", name: "Cosy Scarf", slot: .neck, xp: 500),
        WardrobeItem(id: "beanie", name: "Beanie", slot: .head, xp: 680),
        WardrobeItem(id: "stars", name: "Star Glasses", slot: .eyes, xp: 900),
        WardrobeItem(id: "tophat", name: "Top Hat", slot: .head, xp: 1150),
        WardrobeItem(id: "medal", name: "Gold Medal", slot: .neck, xp: 1450),
        WardrobeItem(id: "wizard", name: "Wizard Hat", slot: .head, xp: 1800),
        WardrobeItem(id: "monocle", name: "Monocle", slot: .eyes, xp: 2200),
        WardrobeItem(id: "crown", name: "Crown", slot: .head, xp: 2700),
    ]

    public static func item(_ id: String?) -> WardrobeItem? {
        id.flatMap { id in items.first { $0.id == id } }
    }

    public static func unlocked(atXP xp: Int) -> [WardrobeItem] {
        items.filter { $0.xp <= xp }
    }

    /// Items unlocked by going from `before` to `after` XP.
    public static func newlyUnlocked(from before: Int, to after: Int) -> [WardrobeItem] {
        items.filter { $0.xp > before && $0.xp <= after }
    }

    /// The next thing to earn, if any.
    public static func next(afterXP xp: Int) -> WardrobeItem? {
        items.first { $0.xp > xp }
    }
}

/// What Pip is wearing: an item id per slot.
public struct PipOutfit: Codable, Sendable, Equatable {
    public var head: String?
    public var eyes: String?
    public var neck: String?

    public init(head: String? = nil, eyes: String? = nil, neck: String? = nil) {
        self.head = head; self.eyes = eyes; self.neck = neck
    }

    public subscript(slot: OutfitSlot) -> String? {
        get {
            switch slot {
            case .head: head
            case .eyes: eyes
            case .neck: neck
            }
        }
        set {
            switch slot {
            case .head: head = newValue
            case .eyes: eyes = newValue
            case .neck: neck = newValue
            }
        }
    }

    /// Puts an item on, or takes it off if Pip is already wearing it.
    public mutating func toggle(_ item: WardrobeItem) {
        self[item.slot] = self[item.slot] == item.id ? nil : item.id
    }

    /// Drops anything not unlocked at `xp` (for example after a reset).
    public func keepingOnly(unlockedAt xp: Int) -> PipOutfit {
        var copy = self
        for slot in OutfitSlot.allCases {
            if let item = Wardrobe.item(copy[slot]), item.xp > xp { copy[slot] = nil }
        }
        return copy
    }
}

public enum Treasure {
    /// XP inside a unit's chest.
    public static let chestXP = 50

    /// Lesson id used to record an opened chest.
    /// Keyed on the unit's first lesson, not its position: inserting a new
    /// stage into the course must not shift which chests count as opened.
    public static func chestID(unit: Int, units: [CourseUnit] = Course.units) -> String {
        guard let first = units.first(where: { $0.id == unit })?.lessonIDs.first else { return "chest-unit-\(unit)" }
        return "chest-\(first)"
    }

    /// Units whose lessons all have at least one star.
    public static func completedUnits(starsByLesson: [String: Int], units: [CourseUnit] = Course.units) -> [Int] {
        units.filter { u in u.lessonIDs.allSatisfy { (starsByLesson[$0] ?? 0) > 0 } }.map(\.id)
    }

    /// Completed units whose chest has not been opened yet.
    public static func chestsToOpen(starsByLesson: [String: Int], opened: Set<String>,
                                    units: [CourseUnit] = Course.units) -> [Int] {
        completedUnits(starsByLesson: starsByLesson, units: units).filter { !opened.contains(chestID(unit: $0, units: units)) }
    }
}
