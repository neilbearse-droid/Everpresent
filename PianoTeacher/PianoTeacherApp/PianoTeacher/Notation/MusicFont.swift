import CoreText
import SwiftUI

/// Bravura, the SMuFL music font (SIL Open Font Licence, bundled).
///
/// Glyphs are drawn as paths rather than text so they sit exactly on their
/// SMuFL reference point (for example the G clef's curl on the G line).
/// In SMuFL the font size equals four staff spaces.
enum MusicFont {
    static let postScriptName = "Bravura"

    enum Glyph: UInt16 {
        case gClef = 0xE050
        case fClef = 0xE062
        case noteheadWhole = 0xE0A2
        case noteheadHalf = 0xE0A3
        case noteheadBlack = 0xE0A4
        case flat = 0xE260
        case natural = 0xE261
        case sharp = 0xE262
        case restWhole = 0xE4E3
        case restHalf = 0xE4E4
        case restQuarter = 0xE4E5
        case rest8th = 0xE4E6
        case rest16th = 0xE4E7
        case flag8thUp = 0xE240
        case flag8thDown = 0xE241
        case flag16thUp = 0xE242
        case flag16thDown = 0xE243
        case augmentationDot = 0xE1E7
        case timeSig0 = 0xE080, timeSig1, timeSig2, timeSig3, timeSig4,
             timeSig5, timeSig6, timeSig7, timeSig8, timeSig9
        case dynamicPiano = 0xE520, dynamicMezzo = 0xE521, dynamicForte = 0xE522

        /// Time-signature digit glyph. (Every digit needs its own case: an
        /// enum raw value with no case is nil, and this crashed on 4/4.)
        static func timeSigDigit(_ d: Int) -> Glyph {
            Glyph(rawValue: 0xE080 + UInt16(max(0, min(9, d)))) ?? .timeSig0
        }
    }

    /// Call once at launch.
    static func register() {
        guard let url = Bundle.main.url(forResource: "Bravura", withExtension: "otf") else {
            print("Bravura.otf is missing from the app bundle; notation will use fallbacks")
            return
        }
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
    }

    /// The glyph as a path with its origin at (0, 0) and y pointing down, plus
    /// its advance width. Nil if the font is not available.
    static func path(_ glyph: Glyph, staffSpace: CGFloat) -> (path: Path, width: CGFloat)? {
        let key = GlyphKey(glyph: glyph.rawValue, size: staffSpace)
        if let cached = cache.object(forKey: key) { return (cached.path, cached.width) }
        let font = CTFontCreateWithName(postScriptName as CFString, staffSpace * 4, nil)
        guard (CTFontCopyPostScriptName(font) as String) == postScriptName else { return nil }
        var character: UniChar = glyph.rawValue
        var glyphID: CGGlyph = 0
        guard CTFontGetGlyphsForCharacters(font, &character, &glyphID, 1),
              let cgPath = CTFontCreatePathForGlyph(font, glyphID, nil) else { return nil }
        var advance = CGSize.zero
        CTFontGetAdvancesForGlyphs(font, .horizontal, &glyphID, &advance, 1)
        let flipped = Path(cgPath).applying(CGAffineTransform(scaleX: 1, y: -1))
        cache.setObject(CachedGlyph(path: flipped, width: advance.width), forKey: key)
        return (flipped, advance.width)
    }

    // Glyph paths are cached: a lesson score draws hundreds of them per frame
    // while it scrolls. NSCache is thread-safe.
    nonisolated(unsafe) private static let cache = NSCache<GlyphKey, CachedGlyph>()

    private final class GlyphKey: NSObject {
        let glyph: UInt16
        let size: CGFloat
        init(glyph: UInt16, size: CGFloat) { self.glyph = glyph; self.size = size }
        override var hash: Int { glyph.hashValue ^ size.hashValue }
        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? GlyphKey else { return false }
            return other.glyph == glyph && other.size == size
        }
    }

    private final class CachedGlyph {
        let path: Path
        let width: CGFloat
        init(path: Path, width: CGFloat) { self.path = path; self.width = width }
    }
}
