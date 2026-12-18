import Foundation

// The concepts the course teaches, in Pip's words. A learn lesson walks
// through one concept as "explain, then check": a short idea, shown on the
// keys, the staff or as a rhythm, followed straight away by a quick task
// that uses it (I do, we do, you do). Practice lessons draw their drills
// from the same concept.
//
// Text rules: one idea per card, at most two short sentences, no baby talk.

/// One concept, e.g. "The treble staff" or "Dotted quarter notes".
public struct Concept: Sendable {
    public enum Show: Sendable, Equatable {
        /// Light these keys on the keyboard, with names.
        case keys([Int])
        /// Draw these notes on the staff, one after another.
        case staff([Int])
        /// Show a rhythm as dots; Pip taps it on `key`.
        case rhythm([Double], key: Int)
        /// Text only.
        case nothing
    }

    public enum Step: Sendable {
        /// Pip explains something. Pip can play it with "Hear it".
        case explain(String, Show)
        /// Play these notes (a note or a chord) on the piano.
        case find([Int], String)
        /// Name a note shown on the staff (choices are MIDI notes).
        case name(Int, [Int], String)
        /// Which of these keys did Pip play?
        case ear([Int], answer: Int, String)
        /// Echo a rhythm on one key.
        case echo([Double], key: Int, String)
        /// A multiple-choice question (no piano).
        case quiz(String, [String], answer: Int)
        /// Press any of these keys (empty: any key at all). The hint is what
        /// the buddy says after a key outside them.
        case anyKey([Int], String, hint: String)
    }

    /// What practice lessons drill.
    public struct Drill: Sendable {
        /// Notes to find and name.
        public var notes: [Int] = []
        /// Rhythms to echo (beats).
        public var rhythms: [[Double]] = []
        /// Quiz questions (question, options, answer index).
        public var quizzes: [(String, [String], Int)] = []
        /// Ear training: groups of keys to choose from.
        public var earSets: [[Int]] = []

        public init(notes: [Int] = [], rhythms: [[Double]] = [], quizzes: [(String, [String], Int)] = [],
                    earSets: [[Int]] = []) {
            self.notes = notes; self.rhythms = rhythms; self.quizzes = quizzes; self.earSets = earSets
        }
    }

    public var id: String
    public var title: String
    public var steps: [Step]
    public var drill: Drill
    /// False for the first ideas, before the staff is taught: the lesson
    /// ends by copying lit keys instead of reading music.
    public var readsMusic: Bool { !Concepts.beforeStaff.contains(id) }
}

/// MIDI number from a name like "C4", "F#3" or "Bb4".
public func midi(_ name: String) -> Int {
    let letters: [Character: Int] = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11]
    var chars = Array(name)
    let base = letters[chars.removeFirst()] ?? 0
    var shift = 0
    while let c = chars.first, c == "#" || c == "b" {
        shift += c == "#" ? 1 : -1
        chars.removeFirst()
    }
    let octave = Int(String(chars)) ?? 4
    return (octave + 1) * 12 + base + shift
}

private func m(_ names: String) -> [Int] { names.split(separator: " ").map { midi(String($0)) } }

/// Every key on the piano whose note is one of these pitch classes
/// (0 = C … 11 = B), e.g. every C, or every black key.
private func everyKey(_ classes: Set<Int>) -> [Int] { (21...108).filter { classes.contains($0 % 12) } }

public enum Concepts {
    /// Ideas taught before the treble staff: no reading music yet.
    public static let beforeStaff: Set<String> = ["hello-piano", "keyboard", "music-alphabet", "finger-numbers", "steady-beat"]

    public static func concept(_ id: String?) -> Concept? {
        guard let id else { return nil }
        return all.first { $0.id == id }
    }

    public static let all: [Concept] = [
        // MARK: First Steps
        Concept(id: "hello-piano", title: "Hello, piano", steps: [
            .explain("Welcome! Sit on the front half of the bench, facing the middle of the piano. Feet flat on the floor.", .nothing),
            .explain("Sit far enough back that your elbows are just in front of your tummy when your hands rest on the keys.", .nothing),
            .explain("The keyboard at the bottom of my screen is a picture of your piano. When a key lights up there, find the same key on your piano.", .keys([60])),
            .explain("Use one finger for now, your pointer. Press a key down with the tip of your finger, then let it come back up.", .nothing),
            .anyKey([], "Press any key you like. Any one at all!", hint: "Press one key down firmly, then let it go."),
            .explain("Every key makes a different sound. Keys on the left sound low, like a bear. Keys on the right sound high, like a bird.", .keys(m("C2 C6"))),
            .anyKey(Array(21...47), "Play any key way down on the left. Make a low, rumbly sound.",
                    hint: "Go further left, down to the low, growly end."),
            .anyKey(Array(73...108), "Now play any key way up on the right. Make a high, tinkly sound.",
                    hint: "Go further right, up to the high, tinkly end."),
            .ear(m("C3 D5"), answer: midi("D5"), "Listen. Did I play a low key or a high key? Play the one you heard."),
            .explain("The piano has white keys and black keys. The black keys are thinner and sit further back.", .keys(m("C#4 D#4 F#4 G#4 A#4"))),
            .anyKey(everyKey([1, 3, 6, 8, 10]), "Play any black key.",
                    hint: "Try one of the thin black keys that sit further back."),
            .quiz("Where are the low sounds on a piano?", ["On the left", "On the right", "In the middle"], answer: 0),
        ], drill: Concept.Drill(notes: m("C4"), earSets: [m("C3 D5"), m("G3 E5")])),

        Concept(id: "keyboard", title: "Finding C", steps: [
            .explain("Look closely at the black keys. They come in little groups: two together, then three together, again and again.", .keys(m("C#4 D#4 F#4 G#4 A#4"))),
            .anyKey(everyKey([1, 3]), "Find a group of TWO black keys. Play either one.",
                    hint: "Look for two black keys side by side, with a gap on each side."),
            .anyKey(everyKey([6, 8, 10]), "Now find a group of THREE black keys. Play any one of them.",
                    hint: "Look for three black keys in a row."),
            .explain("Find a group of two black keys. The white key just to the left of it is C. Every group of two has a C beside it.", .keys(m("C3 C4 C5"))),
            .anyKey(everyKey([0]), "Play any C you can find.",
                    hint: "Find two black keys together, then play the white key just to their left."),
            .explain("The C closest to the middle of the piano, right in front of you, is called middle C. It's home base.", .keys([60])),
            .find([60], "Find middle C and play it."),
            .explain("Seven white keys to the right of middle C is the next C. It sounds like middle C, only higher.", .keys([60, 72])),
            .find([72], "Now find the next C up."),
        ], drill: Concept.Drill(notes: m("C3 C4 C5"), earSets: [m("C3 D5"), m("G3 E5")])),

        Concept(id: "music-alphabet", title: "The music alphabet", steps: [
            .explain("Every white key has a letter name. Music uses just seven letters: A B C D E F G. Then it starts again.", .keys(m("A3 B3 C4 D4 E4 F4 G4"))),
            .explain("Start on middle C and walk right, one white key at a time: C, D, E, F, G, A, B, and then C again.", .keys(m("C4 D4 E4 F4 G4 A4 B4 C5"))),
            .quiz("What comes after G?", ["H", "A", "C"], answer: 1),
            .explain("D sits between the two black keys. E is just right of them.", .keys(m("D4 E4"))),
            .find([62], "Play D: between the two black keys."),
            .explain("F is just left of the three black keys. G and A are inside them, B is at the end.", .keys(m("F4 G4 A4 B4"))),
            .find([65], "Play F."),
            .find([71], "Play B."),
            .quiz("Which note is just left of the two black keys?", ["E", "F", "C"], answer: 2),
        ], drill: Concept.Drill(notes: m("C4 D4 E4 F4 G4 A4 B4"),
                        quizzes: [("What comes before C?", ["B", "D", "A"], 0),
                                  ("Which key sits between the two black keys?", ["C", "D", "E"], 1)])),

        Concept(id: "finger-numbers", title: "Finger numbers", steps: [
            .explain("Pianists number their fingers: thumb is 1, pinkie is 5. Same on both hands.", .nothing),
            .quiz("Which finger is 3?", ["Index", "Middle", "Ring"], answer: 1),
            .explain("C position: right thumb on middle C, one finger per key up to G.", .keys(m("C4 D4 E4 F4 G4"))),
            .find([64], "Play E with finger 3."),
            .find([67], "Play G with finger 5."),
            .explain("Curve your fingers like you're holding a small ball. Play with the fingertips.", .nothing),
        ], drill: Concept.Drill(notes: m("C4 D4 E4 F4 G4"),
                        quizzes: [("Your thumb is finger…", ["1", "5", "0"], 0),
                                  ("In C position, which finger plays G?", ["4", "5", "3"], 1)])),

        Concept(id: "steady-beat", title: "Feel the beat", steps: [
            .explain("Music has a steady beat, like a heartbeat. A quarter note lasts one beat.", .rhythm([0, 1, 2, 3], key: 60)),
            .echo([0, 1, 2, 3], key: 60, "Tap four steady beats on C."),
            .explain("A half note lasts two beats: play, then hold while you count 2.", .rhythm([0, 2], key: 60)),
            .echo([0, 1, 2], key: 60, "Ta, ta, ta-a: tap it back."),
            .explain("A whole note lasts four beats. Count 1-2-3-4 while it rings.", .rhythm([0, 4], key: 60)),
            .quiz("How many beats does a half note last?", ["1", "2", "4"], answer: 1),
        ], drill: Concept.Drill(notes: m("C4 D4 E4"),
                        rhythms: [[0, 1, 2], [0, 2, 3], [0, 1, 2, 3], [0, 1, 3]],
                        quizzes: [("A whole note lasts…", ["2 beats", "3 beats", "4 beats"], 2)])),

        Concept(id: "treble-staff", title: "The treble staff", steps: [
            .explain("Music is written on five lines, the staff. Higher on the staff means higher on the piano.", .staff(m("C4 E4 G4"))),
            .explain("The treble clef (𝄞) is for the right hand. Middle C sits on its own little line below.", .staff([60])),
            .name(60, m("C4 D4 E4"), "What's this note called?"),
            .explain("Notes sit on a line or in a space. Each step up the staff is the next letter.", .staff(m("C4 D4 E4 F4 G4"))),
            .name(64, m("D4 E4 F4"), "Count up from middle C. What's this one?"),
            .name(67, m("F4 G4 A4"), "And this one, on the second line?"),
            .find([67], "Play the note on the second line: G."),
        ], drill: Concept.Drill(notes: m("C4 D4 E4 F4 G4"))),

        Concept(id: "steps-skips", title: "Steps and skips", steps: [
            .explain("A step goes to the very next key, line to space. Like C to D.", .staff(m("C4 D4"))),
            .explain("A skip jumps over one key, line to line or space to space. Like C to E.", .staff(m("C4 E4"))),
            .quiz("C to E is a…", ["Step", "Skip", "Repeat"], answer: 1),
            .explain("When the next note is on the same line or space, it's a repeat.", .staff(m("E4 E4"))),
            .ear(m("D4 E4"), answer: midi("D4"), "I start on C. Did I step to D or skip to E?"),
            .quiz("Line to the next line is a…", ["Step", "Skip"], answer: 1),
        ], drill: Concept.Drill(notes: m("C4 D4 E4 F4 G4"),
                        quizzes: [("Space to the next space is a…", ["Step", "Skip"], 1),
                                  ("Line to the space just above is a…", ["Step", "Skip"], 0)],
                        earSets: [m("D4 E4"), m("E4 F4")])),

        Concept(id: "bass-clef", title: "The bass clef", steps: [
            .explain("The bass clef (𝄢) is for the left hand and the low notes.", .staff(m("C3 E3 G3"))),
            .explain("Left-hand C position: pinkie on the C below middle C, thumb on G.", .keys(m("C3 D3 E3 F3 G3"))),
            .find([48], "Play low C with your left pinkie."),
            .name(48, m("C3 E3 G3"), "This note sits in the second space of the bass staff. Name it."),
            .name(55, m("F3 G3 A3"), "And this one on the top line?"),
            .find([55], "Play it with your left thumb."),
        ], drill: Concept.Drill(notes: m("C3 D3 E3 F3 G3"))),

        // MARK: Prep A
        Concept(id: "eighth-notes", title: "Eighth notes", steps: [
            .explain("An eighth note is half a beat. Two of them fit in one beat: “ti-ti”.", .rhythm([0, 0.5, 1, 1.5], key: 60)),
            .echo([0, 0.5, 1, 2], key: 60, "Ti-ti ta ta. Tap it back."),
            .explain("Eighth notes are usually joined by a beam, so you can see the pairs.", .rhythm([0, 1, 1.5, 2, 2.5, 3], key: 64)),
            .echo([0, 1, 1.5, 2], key: 64, "Ta ti-ti ta."),
            .quiz("How many eighth notes fit in one beat?", ["1", "2", "4"], answer: 1),
        ], drill: Concept.Drill(notes: m("C4 D4 E4"),
                        rhythms: [[0, 0.5, 1, 2], [0, 1, 1.5, 2], [0, 0.5, 1, 1.5, 2], [0, 1, 2, 2.5, 3]])),

        Concept(id: "rests", title: "Rests", steps: [
            .explain("A rest is a beat of silence. It counts just as much as a note.", .rhythm([0, 1, 3], key: 60)),
            .echo([0, 1, 3], key: 60, "Play, play, rest, play. Feel the empty beat."),
            .explain("A quarter rest is one beat. A half rest sits on a line, a whole rest hangs below it.", .nothing),
            .quiz("A quarter rest lasts…", ["Half a beat", "1 beat", "2 beats"], answer: 1),
            .echo([0, 2, 3], key: 62, "Play, rest, play, play."),
        ], drill: Concept.Drill(notes: m("C4 E4 G4"), rhythms: [[0, 1, 3], [0, 2, 3], [1, 2, 3], [0, 1, 2]])),

        Concept(id: "three-four", title: "Three beats in a bar", steps: [
            .explain("The time signature tells you how to count. 3/4 means three beats in every bar.", .rhythm([0, 1, 2, 3, 4, 5], key: 60)),
            .explain("The first beat of each bar is the strong one: ONE two three. That's a waltz.", .rhythm([0, 3], key: 48)),
            .echo([0, 1, 2, 3], key: 60, "Tap two bars of three: 1 2 3, 1."),
            .explain("A dotted half note lasts a whole bar of 3/4: three beats.", .rhythm([0, 3], key: 64)),
            .quiz("In 3/4, how many beats are in a bar?", ["2", "3", "4"], answer: 1),
        ], drill: Concept.Drill(notes: m("C4 E4 G4"), rhythms: [[0, 1, 2], [0, 2, 3], [0, 1, 3]])),

        Concept(id: "hands-together", title: "Hands together", steps: [
            .explain("Both hands in C position: left pinkie on low C, right thumb on middle C.", .keys(m("C3 G3 C4 G4"))),
            .find(m("C3 C4"), "Play both Cs at the same time."),
            .find(m("E3 E4"), "Now both Es: finger 3 in both hands."),
            .explain("Start slowly. Watch the right hand, and let the left hand feel its way.", .nothing),
            .find(m("G3 C4"), "Left thumb on G, right thumb on C, together."),
        ], drill: Concept.Drill(notes: m("C3 E3 G3 C4 E4 G4"))),

        // MARK: Prep B
        Concept(id: "intervals", title: "Intervals", steps: [
            .explain("An interval is the distance between two notes. Count the letters, including both ends.", .staff(m("C4 E4"))),
            .quiz("C to E: C D E. What interval is it?", ["2nd", "3rd", "5th"], answer: 1),
            .explain("Played one after the other it's melodic. Played together it's harmonic.", .keys(m("C4 G4"))),
            .find(m("C4 E4"), "Play a harmonic 3rd: C and E together."),
            .find(m("C4 G4"), "Now a 5th: C and G, thumb and pinkie."),
            .ear(m("E4 G4"), answer: midi("G4"), "Up from C: did I play a 3rd (E) or a 5th (G)?"),
        ], drill: Concept.Drill(notes: m("C4 D4 E4 F4 G4"),
                        quizzes: [("C to G is a…", ["4th", "5th", "6th"], 1),
                                  ("D to F is a…", ["2nd", "3rd", "4th"], 1),
                                  ("Two notes played together make a…", ["Melodic interval", "Harmonic interval"], 1)],
                        earSets: [m("E4 G4"), m("D4 F4")])),

        Concept(id: "sharps-flats", title: "Sharps and flats", steps: [
            .explain("A sharp (♯) raises a note to the very next key on the right, usually a black key.", .keys(m("F4 F#4"))),
            .find([66], "Play F sharp."),
            .explain("A flat (♭) lowers a note to the very next key on the left.", .keys(m("B4 Bb4"))),
            .find([70], "Play B flat."),
            .explain("A natural (♮) cancels a sharp or flat.", .nothing),
            .quiz("A sharp moves a note…", ["Up one key", "Down one key", "Up an octave"], answer: 0),
            .quiz("The black key between C and D is C♯. What else is it called?", ["D♭", "B♯", "E♭"], answer: 0),
        ], drill: Concept.Drill(notes: m("F#4 Bb4 C#4 Eb4 G4"),
                        quizzes: [("A flat moves a note…", ["Up one key", "Down one key"], 1)])),

        Concept(id: "chords", title: "Chords", steps: [
            .explain("A chord is three or more notes together. Stack two skips: C, E, G.", .keys(m("C4 E4 G4"))),
            .find(m("C4 E4 G4"), "Play a C major chord: fingers 1, 3, 5."),
            .explain("The bottom note names it. F major is F, A, C. G major is G, B, D.", .keys(m("F4 A4 C5"))),
            .find(m("G4 B4 D5"), "Play a G major chord."),
            .quiz("What notes make an F major chord?", ["F A C", "F G A", "E G B"], answer: 0),
        ], drill: Concept.Drill(notes: m("C4 E4 G4 F4 A4"),
                        quizzes: [("C major is…", ["C E G", "C D E", "C F A"], 0)])),

        // MARK: Level 1
        Concept(id: "key-signatures", title: "Key signatures", steps: [
            .explain("A key signature sits at the start of every line. It says which notes are always sharp or flat.", .nothing),
            .explain("One sharp, on the F line, means G major: every F becomes F♯.", .keys(m("G4 A4 B4 C5 D5 E5 F#5 G5"))),
            .find([78], "Play the F♯ at the top of a G major scale."),
            .explain("One flat, on the B line, means F major: every B becomes B♭.", .keys(m("F4 G4 A4 Bb4 C5 D5 E5 F5"))),
            .quiz("A key signature with one flat is…", ["G major", "F major", "C major"], answer: 1),
            .quiz("In G major, every F is…", ["F♯", "F♭", "F"], answer: 0),
        ], drill: Concept.Drill(notes: m("G4 A4 B4 F#4 D5"),
                        quizzes: [("One sharp is the key of…", ["G major", "D major", "F major"], 0)])),

        Concept(id: "dotted-quarter", title: "Dotted rhythms", steps: [
            .explain("A dot adds half the note's length. A dotted quarter lasts one and a half beats.", .rhythm([0, 1.5, 2], key: 64)),
            .explain("It's almost always followed by an eighth: long, short. “Ta-a ti”.", .rhythm([0, 1.5, 2, 3], key: 64)),
            .echo([0, 1.5, 2], key: 64, "Long, short, long. Tap it back."),
            .echo([0, 1, 2.5, 3], key: 62, "Ta, ta-a ti, ta."),
            .quiz("A dotted half note lasts…", ["2 beats", "3 beats", "4 beats"], answer: 1),
        ], drill: Concept.Drill(notes: m("D4 E4 F4"), rhythms: [[0, 1.5, 2], [0, 1, 2.5, 3], [0, 1.5, 2, 3]])),

        Concept(id: "major-minor", title: "Major and minor", steps: [
            .explain("Major sounds bright. Here's a C major five-finger pattern.", .keys(m("C4 D4 E4 F4 G4"))),
            .explain("Minor sounds darker. Lower the middle note: C D E♭ F G.", .keys(m("C4 D4 Eb4 F4 G4"))),
            .ear(m("E4 Eb4"), answer: midi("Eb4"), "Did I play the major middle note or the minor one?"),
            .explain("A minor uses only white keys: A B C D E.", .keys(m("A3 B3 C4 D4 E4"))),
            .find(m("A3 C4 E4"), "Play an A minor chord: A, C, E."),
            .quiz("To turn C major into C minor, you lower…", ["C", "E", "G"], answer: 1),
        ], drill: Concept.Drill(notes: m("A3 B3 C4 D4 E4"),
                        quizzes: [("Minor usually sounds…", ["Brighter", "Darker"], 1)],
                        earSets: [m("E4 Eb4"), m("A4 Ab4")])),

        // MARK: Level 2
        Concept(id: "scales", title: "Scales", steps: [
            .explain("A scale is all the letters in order, from one note to the same note an octave up.", .keys(m("C4 D4 E4 F4 G4 A4 B4 C5"))),
            .explain("Fingers 1-2-3, then tuck your thumb under to F, then 1-2-3-4-5 to the top C.", .staff(m("C4 D4 E4 F4 G4 A4 B4 C5"))),
            .find([65], "Play E with finger 3, then tuck your thumb under to F."),
            .explain("Coming down, finger 3 crosses over the thumb from F to E.", .keys(m("F4 E4"))),
            .quiz("How many different letters are in a scale?", ["5", "7", "8"], answer: 1),
            .explain("G major is the same pattern starting on G, with F♯.", .keys(m("G4 A4 B4 C5 D5 E5 F#5 G5"))),
        ], drill: Concept.Drill(notes: m("C4 F4 G4 C5 F#5"),
                        quizzes: [("In a C major scale, the thumb tucks under to…", ["E", "F", "G"], 1)])),

        Concept(id: "primary-chords", title: "Chord progressions", steps: [
            .explain("Number the notes of a scale 1 to 7. Chords built on 1, 4 and 5 are the main ones: I, IV, V.", .keys(m("C4 F4 G4"))),
            .find(m("C4 E4 G4"), "Play I in C: C major."),
            .find(m("C4 F4 A4"), "Play IV: F major, with C on the bottom."),
            .find(m("B3 D4 G4"), "Play V: G major, with B on the bottom."),
            .explain("Loads of songs use I–V–vi–IV. In C: C, G, A minor, F. Hear it?", .keys(m("C4 E4 G4"))),
            .quiz("In C major, the V chord is…", ["F", "G", "A minor"], answer: 1),
        ], drill: Concept.Drill(notes: m("C4 F4 G4 A4"),
                        quizzes: [("The IV chord in C is…", ["F", "G", "D minor"], 0),
                                  ("vi in C major is…", ["A minor", "E minor", "D minor"], 0)],
                        earSets: [m("C4 F4 G4")])),

        Concept(id: "six-eight", title: "6/8 time", steps: [
            .explain("6/8 has six eighth-note beats per bar, felt in two big pulses: ONE two three FOUR five six.", .rhythm([0, 0.5, 1, 1.5, 2, 2.5], key: 60)),
            .explain("A dotted quarter fills one big pulse. Two of them fill the bar.", .rhythm([0, 1.5, 3, 4.5], key: 60)),
            .echo([0, 1.5, 3, 4], key: 60, "Row, row, row your boat: tap it."),
            .quiz("6/8 is usually felt in…", ["2 big beats", "3 beats", "6 slow beats"], answer: 0),
        ], drill: Concept.Drill(notes: m("C4 D4 E4"), rhythms: [[0, 1.5, 3, 4.5], [0, 1, 1.5, 3], [0, 0.5, 1, 1.5]])),

        // MARK: Level 1: motifs
        Concept(id: "motifs", title: "Motifs", steps: [
            .explain("A motif is a tiny musical idea, just a few notes. Composers repeat it, move it and build whole pieces from it.", .staff(m("C4 D4 E4 C4"))),
            .find(m("C4"), "Here's a motif: C, D, E, C. Start it on C."),
            .explain("Now the same shape, one step higher: D, E, F, D. That's called a sequence.", .staff(m("D4 E4 F4 D4"))),
            .echo([0, 0.5, 1, 1.5], key: 64, "Beethoven's famous motif is short-short-short-LONG. Tap it."),
            .ear(m("C4 G4"), answer: midi("G4"), "Which note started my motif: C or G?"),
            .quiz("Moving a motif higher or lower is called…", ["A sequence", "A scale", "A chord"], answer: 0),
        ], drill: Concept.Drill(notes: m("C4 D4 E4 G4"), rhythms: [[0, 0.5, 1, 1.5], [0, 0.5, 1, 2], [0, 1, 1.5, 2]],
                        quizzes: [("A motif is…", ["A short musical idea", "A whole song", "A key signature"], 0),
                                  ("Carol of the Bells is built on a motif of how many notes?", ["2", "4", "8"], 1)],
                        earSets: [m("C4 E4 G4")])),

        // MARK: Pop Studio
        Concept(id: "chord-symbols", title: "Chord charts", steps: [
            .explain("Pop players read chord charts: letters that name whole chords. A capital letter alone means a major chord.", .keys(m("C4 E4 G4"))),
            .find(m("C4 E4 G4"), "C means C major: C, E, G. Play it."),
            .explain("A small m means minor. Am is A minor: A, C, E. Same letters as C major, but darker.", .keys(m("C4 E4 A4"))),
            .find(m("C4 E4 A4"), "Play Am, with C on the bottom: C, E, A."),
            .explain("F is F, A, C. G is G, B, D. With C and Am that's four chords: enough for a thousand songs.", .keys(m("C4 F4 A4"))),
            .find(m("C4 F4 A4"), "Play F: C, F, A."),
            .quiz("What does the m in Dm mean?", ["Major", "Minor", "Middle"], answer: 1),
            .quiz("Which notes make G?", ["G B D", "G A B", "G C E"], answer: 0),
        ], drill: Concept.Drill(notes: m("C4 E4 G4 A4 F4"),
                        quizzes: [("Em is…", ["E major", "E minor", "E and M"], 1),
                                  ("Which chord is C, E, G?", ["C", "Am", "F"], 0),
                                  ("Which is a minor chord?", ["F", "G", "Am"], 2)],
                        earSets: [m("C4 E4 G4"), m("C4 E4 A4")])),

        Concept(id: "pop-loop", title: "The pop loop", steps: [
            .explain("Number the chords of a key with Roman numerals. In C: C is I, F is IV, G is V, and A minor is vi (small, because it's minor).", .keys(m("C4 F4 G4 A4"))),
            .explain("I–V–vi–IV: C, G, Am, F. This one loop is under a huge number of hit songs.", .keys(m("E4 G4 C5"))),
            .find(m("E4 G4 C5"), "I: play C, with C on top: E, G, C."),
            .find(m("D4 G4 B4"), "V: G, with B on top: D, G, B."),
            .find(m("E4 A4 C5"), "vi: Am: E, A, C."),
            .find(m("F4 A4 C5"), "IV: F: F, A, C."),
            .explain("Start the same loop on vi and it turns moody: Am, F, C, G. Same chords, different feeling.", .keys(m("E4 A4 C5"))),
            .quiz("In C major, vi is…", ["A minor", "G", "F"], answer: 0),
        ], drill: Concept.Drill(notes: m("C4 G4 A4 F4"),
                        quizzes: [("I–V–vi–IV in C is…", ["C G Am F", "C F G C", "Am F C G"], 0),
                                  ("Why is vi written in small letters?", ["It's quiet", "It's a minor chord", "It's short"], 1)],
                        earSets: [m("C4 F4 G4")])),

        Concept(id: "inversions", title: "Inversions", steps: [
            .explain("An inversion is a chord with its notes in a different order. C, E, G and E, G, C are both C major.", .keys(m("C4 E4 G4"))),
            .find(m("C4 E4 G4"), "Root position: C on the bottom."),
            .find(m("E4 G4 C5"), "First inversion: move C to the top. E, G, C."),
            .find(m("G4 C5 E5"), "Second inversion: G on the bottom. G, C, E."),
            .explain("Pianists pick the inversion that keeps the hand still. From C to F, only two fingers move.", .keys(m("C4 F4 A4"))),
            .find(m("C4 F4 A4"), "F with C on the bottom: C, F, A. Your thumb stays put."),
            .quiz("E, G, C is which chord?", ["C major", "E minor", "G major"], answer: 0),
        ], drill: Concept.Drill(notes: m("C4 E4 G4 C5"),
                        quizzes: [("Inversions help you…", ["Play louder", "Move your hand less", "Play faster scales"], 1),
                                  ("B, D, G is which chord?", ["B minor", "G major", "D major"], 1)],
                        earSets: [m("C4 E4 G4")])),

        Concept(id: "syncopation", title: "Syncopation", steps: [
            .explain("Count 1 and 2 and 3 and 4 and. Syncopation puts notes on the ands, between the beats.", .rhythm([0, 0.5, 1, 1.5, 2, 2.5, 3, 3.5], key: 60)),
            .echo([0, 1, 2, 3], key: 60, "First, straight on the beats. Tap it."),
            .echo([0, 0.5, 1.5, 2], key: 60, "Now push one note early, onto the and. Tap it."),
            .explain("Ragtime, funk and pop all live on the off-beat. It's what makes music groove.", .rhythm([0.5, 1.5, 2.5, 3.5], key: 64)),
            .echo([0.5, 1.5, 2.5, 3.5], key: 64, "All four on the ands. Tap it."),
            .quiz("Syncopated notes land…", ["Only on beat 1", "Between the beats", "After the song"], answer: 1),
        ], drill: Concept.Drill(notes: m("C4 E4 G4"), rhythms: [[0, 0.5, 1.5, 2], [0.5, 1.5, 2.5, 3.5], [0, 1.5, 2, 3]],
                        quizzes: [("Ragtime is famous for…", ["Syncopation", "Silence", "Slow tempos"], 0)])),

        Concept(id: "pop-patterns", title: "Pop piano patterns", steps: [
            .explain("Pop pianists split the work: the left hand plays the bass note on the beat, the right hand fills in the chord.", .keys(m("C3 C4 E4 G4"))),
            .find(m("C3"), "Left hand: bass note C, on beat 1."),
            .find(m("C4 E4 G4"), "Right hand: the C chord on 2, 3 and 4."),
            .explain("Boom, chick, chick, chick. Change the bass note and the chord together and the whole band is in your hands.", .rhythm([0, 1, 2, 3], key: 48)),
            .find(m("A3"), "Left hand: A for the Am bar."),
            .quiz("In boom-chick, the left hand plays…", ["The bass note on the beat", "The melody", "Nothing"], answer: 0),
        ], drill: Concept.Drill(notes: m("C3 G3 A3 F3"), rhythms: [[0, 1, 2, 3], [0, 1, 1.5, 2.5]],
                        quizzes: [("The bass note of Am is…", ["A", "C", "E"], 0),
                                  ("The bass note of F is…", ["A", "F", "C"], 1)],
                        earSets: [m("C3 F3 G3")])),

        Concept(id: "twelve-bar", title: "The 12-bar blues", steps: [
            .explain("The 12-bar blues is a road map: four bars of I, two of IV, two of I, then V, IV, I, V. In C: C, F, G.", .keys(m("C3 F3 G3"))),
            .find(m("C3"), "Bars 1 to 4 sit on I. Play the C."),
            .find(m("F3"), "Bars 5 and 6 move to IV. Play the F."),
            .find(m("G3"), "Bar 9 is V. Play the G."),
            .explain("Blues grew up in the American South around 1900. Rock and roll took the same twelve bars and turned up the volume.", .nothing),
            .quiz("How many bars are in a 12-bar blues?", ["8", "12", "16"], answer: 1),
            .quiz("In C, the IV chord is…", ["F", "G", "D"], answer: 0),
        ], drill: Concept.Drill(notes: m("C3 F3 G3"),
                        quizzes: [("Bar 9 of a 12-bar blues is…", ["I", "IV", "V"], 2),
                                  ("The 12-bar blues uses which chords?", ["I, IV, V", "I, ii, iii", "Only I"], 0)],
                        earSets: [m("C3 F3 G3")])),

        Concept(id: "blues-scale", title: "The blues scale", steps: [
            .explain("The blues scale has six notes. In C: C, E♭, F, F♯, G, B♭. The flats give it its attitude.", .keys(m("C4 Eb4 F4 F#4 G4 Bb4"))),
            .find(m("Eb4"), "Play E♭: the black key just left of E."),
            .find(m("F#4"), "Play F♯: the 'blue note' that slides into G."),
            .find(m("Bb4"), "Play B♭."),
            .ear(m("E4 Eb4"), answer: midi("Eb4"), "Bluesy or bright? Was that E♭ or E?"),
            .explain("A riff is a short phrase you repeat. Make one from the blues scale and you're writing rock.", .staff(m("C4 Eb4 F4 F#4 G4"))),
            .quiz("Which note is NOT in the C blues scale?", ["E♭", "B♭", "D"], answer: 2),
        ], drill: Concept.Drill(notes: m("C4 Eb4 F4 F#4 G4 Bb4"), rhythms: [[0, 0.5, 1, 1.5, 2], [0, 0.5, 1, 2, 2.5]],
                        quizzes: [("A riff is…", ["A repeated short phrase", "A key signature", "A rest"], 0),
                                  ("How many notes are in the blues scale?", ["5", "6", "7"], 1)],
                        earSets: [m("E4 Eb4"), m("F4 F#4 G4")])),

        // MARK: Level 3
        Concept(id: "arpeggios", title: "Arpeggios", steps: [
            .explain("An arpeggio is a chord played one note at a time, like a harp.", .keys(m("C4 E4 G4 C5"))),
            .find([60], "Start on C: we'll walk up the chord."),
            .find([64], "Now E…"),
            .find([67], "…and G."),
            .explain("Broken chords make big, flowing music. Bach's Prelude in C is built from them.", .staff(m("C4 E4 G4 C5 E5"))),
            .quiz("An arpeggio is…", ["A scale", "A chord, one note at a time", "A fast trill"], answer: 1),
        ], drill: Concept.Drill(notes: m("C4 E4 G4 C5"),
                        quizzes: [("Which notes make a C arpeggio?", ["C E G", "C D E", "C F A"], 0)])),

        Concept(id: "minor-keys", title: "Minor keys", steps: [
            .explain("A minor is the relative minor of C major: same key signature, darker home.", .keys(m("A3 B3 C4 D4 E4 F4 G4 A4"))),
            .explain("In minor pieces the 7th note is often raised: G becomes G♯. That's harmonic minor.", .keys(m("G#4 A4"))),
            .find([68], "Play G♯."),
            .ear(m("G4 G#4"), answer: midi("G#4"), "Was that G or G♯?"),
            .quiz("The relative minor of C major is…", ["A minor", "C minor", "E minor"], answer: 0),
        ], drill: Concept.Drill(notes: m("A3 C4 E4 G#4 A4"),
                        quizzes: [("A harmonic minor raises the…", ["3rd", "6th", "7th"], 2)],
                        earSets: [m("G4 G#4")])),
    ]
}
