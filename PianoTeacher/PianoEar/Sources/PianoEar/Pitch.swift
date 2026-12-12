import Foundation

/// Piano keys are identified by MIDI note number throughout PianoEar.
/// Middle C (C4) is 60, the A above it (A4) is 69. An 88-key piano runs
/// from A0 (21) to C8 (108).
public enum Piano {
    public static let lowestKey = 21
    public static let highestKey = 108
    public static let keyCount = 88

    /// Index into an 88-element per-key array.
    @inlinable public static func index(_ midi: Int) -> Int { midi - lowestKey }
    @inlinable public static func midi(index: Int) -> Int { index + lowestKey }

    private static let sharpNames = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
    private static let flatNames = ["C", "Db", "D", "Eb", "E", "F", "Gb", "G", "Ab", "A", "Bb", "B"]

    /// "C4", "F#3", "Bb5".
    public static func name(_ midi: Int, preferFlats: Bool = false) -> String {
        let pc = ((midi % 12) + 12) % 12
        let octave = midi / 12 - 1
        return (preferFlats ? flatNames[pc] : sharpNames[pc]) + String(octave)
    }

    /// Parses "C4", "F#3", "Bb5", "c#4". Returns nil when it is not a note name.
    public static func midi(named name: String) -> Int? {
        var s = Substring(name.trimmingCharacters(in: .whitespaces))
        guard let letter = s.first?.uppercased(), let base = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11][letter] else { return nil }
        s = s.dropFirst()
        var offset = 0
        while let c = s.first, c == "#" || c == "b" || c == "♯" || c == "♭" {
            offset += (c == "#" || c == "♯") ? 1 : -1
            s = s.dropFirst()
        }
        guard let octave = Int(s) else { return nil }
        return (octave + 1) * 12 + base + offset
    }

    /// True for the black keys.
    public static func isBlack(_ midi: Int) -> Bool {
        [1, 3, 6, 8, 10].contains(((midi % 12) + 12) % 12)
    }
}

/// The piano's tuning, as measured during calibration. Acoustic pianos are
/// often a little flat or sharp of A = 440 Hz; every expected frequency is
/// shifted to match.
public struct Tuning: Sendable, Codable, Equatable {
    /// Frequency of A4 on this piano, in Hz.
    public var a4Hz: Double

    public init(a4Hz: Double = 440) { self.a4Hz = a4Hz }

    public static let standard = Tuning()

    /// Offset from A = 440 in cents (positive means sharp).
    public var centsFrom440: Double { 1200 * log2(a4Hz / 440) }

    /// Fundamental frequency of a key (fractional MIDI numbers allowed).
    public func frequency(_ midi: Double) -> Double {
        a4Hz * pow(2, (midi - 69) / 12)
    }

    public func frequency(_ midi: Int) -> Double { frequency(Double(midi)) }
}
