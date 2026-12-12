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
        let font = CTFontCreateWithName(postScriptName as CFString, staffSpace * 4, nil)
        guard (CTFontCopyPostScriptName(font) as String) == postScriptName else { return nil }
        var character: UniChar = glyph.rawValue
        var glyphID: CGGlyph = 0
        guard CTFontGetGlyphsForCharacters(font, &character, &glyphID, 1),
              let cgPath = CTFontCreatePathForGlyph(font, glyphID, nil) else { return nil }
        var advance = CGSize.zero
        CTFontGetAdvancesForGlyphs(font, .horizontal, &glyphID, &advance, 1)
        let flipped = Path(cgPath).applying(CGAffineTransform(scaleX: 1, y: -1))
        return (flipped, advance.width)
    }
}
