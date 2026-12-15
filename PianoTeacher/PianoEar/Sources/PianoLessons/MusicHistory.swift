import Foundation

// Music history: who wrote each song, when, and why it matters. Every song
// lesson opens with a short story card and ends with one quick question
// about it (retrieval practice). Finishing a song collects its card for the
// Time Machine, a timeline from the Baroque to today's pop.
//
// Facts are kept short, true and checkable. "The story goes" marks a famous
// tale that historians aren't sure of.

public enum Era: String, Sendable, CaseIterable, Identifiable {
    case baroque, classical, romantic, folk, american, modern
    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .baroque: "Baroque"
        case .classical: "Classical"
        case .romantic: "Romantic"
        case .folk: "Folk tunes"
        case .american: "American songs"
        case .modern: "Modern & Pop"
        }
    }

    public var years: String {
        switch self {
        case .baroque: "1600–1750"
        case .classical: "1750–1820"
        case .romantic: "1820–1900"
        case .folk: "Centuries old"
        case .american: "1800s–1900s"
        case .modern: "1900–today"
        }
    }

    public var blurb: String {
        switch self {
        case .baroque: "Busy, patterned music, often several tunes woven together. Harpsichords and organs."
        case .classical: "Clear tunes, balanced phrases, and the brand-new piano."
        case .romantic: "Big feelings, big stories, and national pride."
        case .folk: "Songs passed from person to person, long before anyone wrote down who made them."
        case .american: "Hymns, spirituals and parlour songs that grew into jazz and pop."
        case .modern: "Recordings, radio and electric sound: doo-wop, rock, synths and the chord loops behind today's hits."
        }
    }

    /// A palette name the app maps to a colour.
    public var colorName: String {
        switch self {
        case .baroque: "orange"
        case .classical: "blue"
        case .romantic: "purple"
        case .folk: "green"
        case .american: "pink"
        case .modern: "teal"
        }
    }
}

/// A collectible card: a composer, or the story of a traditional tune.
public struct MusicStory: Sendable, Identifiable, Equatable {
    public var id: String
    public var name: String
    /// Years and place, e.g. "1770–1827 · Germany".
    public var detail: String
    public var era: Era
    /// For placing on the timeline.
    public var year: Int
    /// The facts, most surprising first. The first one is told before the song.
    public var facts: [String]
    /// What to listen for in our song.
    public var listenFor: String
    /// The question at the end of the lesson (question, options, answer).
    public var question: String
    public var options: [String]
    public var answer: Int
    /// The songs that unlock this card.
    public var lessonIDs: [String]

    public var initials: String {
        name.split(separator: " ").filter { $0.first?.isUppercase == true }.prefix(2).map { String($0.first!) }.joined()
    }
}

public enum MusicHistory {
    public static func story(forLesson id: String) -> MusicStory? {
        all.first { $0.lessonIDs.contains(id) }
    }

    public static func story(_ id: String) -> MusicStory? { all.first { $0.id == id } }

    /// Cards collected, given the lessons finished (any stars).
    public static func collected(finishedLessons: Set<String>) -> [MusicStory] {
        all.filter { !$0.lessonIDs.filter(finishedLessons.contains).isEmpty }
    }

    /// Oldest first.
    public static var timeline: [MusicStory] { all.sorted { $0.year < $1.year } }

    public static let all: [MusicStory] = [
        // MARK: Holiday carols
        MusicStory(id: "mendelssohn", name: "Felix Mendelssohn", detail: "1809–1847 · Germany", era: .romantic, year: 1840,
                   facts: ["Mendelssohn wrote this tune in 1840 to celebrate the printing press, not Christmas.",
                           "He said the music would never suit sacred words. Fifteen years later, someone fitted it to a carol anyway.",
                           "Charles Wesley's words began as “Hark how all the welkin rings”. Welkin is an old word for the sky."],
                   listenFor: "The opening leap: G jumps up a fourth to C, like a trumpet call.",
                   question: "Mendelssohn first wrote this tune to celebrate…", options: ["The printing press", "A king's wedding", "A new year"], answer: 0,
                   lessonIDs: ["song-hark-herald"]),
        MusicStory(id: "wenceslas", name: "Good King Wenceslas", detail: "1582 tune · Finland and Bohemia", era: .folk, year: 1582,
                   facts: ["The tune was first printed in 1582 in a Finnish song book, as a carol about spring flowers.",
                           "Wenceslas was a real duke of Bohemia, about 1,100 years ago. He's a patron saint of the Czech Republic.",
                           "The Feast of Stephen in the first line is December 26, the day after Christmas."],
                   listenFor: "G, G, G, A, G, G, D: the king marching out into the snow.",
                   question: "The tune was first a song about…", options: ["Spring flowers", "A snowstorm", "A battle"], answer: 0,
                   lessonIDs: ["song-wenceslas"]),
        MusicStory(id: "joy-to-the-world", name: "Joy to the World", detail: "Words 1719 · tune 1839", era: .american, year: 1839,
                   facts: ["Isaac Watts wrote the words in 1719, from Psalm 98. He didn't write it as a Christmas song.",
                           "Lowell Mason set it to this tune in 1839. He said it came from Handel, but historians aren't sure.",
                           "The first eight notes are a whole major scale, walking from the top C down to the bottom C."],
                   listenFor: "Eight notes stepping down, one for each step of the scale.",
                   question: "The first eight notes of Joy to the World make…", options: ["A scale", "A chord", "A trill"], answer: 0,
                   lessonIDs: ["song-joy-to-the-world"]),
        // MARK: The deep expansion
        MusicStory(id: "foster", name: "Stephen Foster", detail: "1826–1864 · USA", era: .american, year: 1848,
                   facts: ["Oh! Susanna came out in 1848. Gold rush miners sang it on their way to California in 1849.",
                           "Foster was one of the first Americans to try to earn a living just from writing songs.",
                           "He also wrote Camptown Races and Beautiful Dreamer."],
                   listenFor: "The tune climbs C, D, E, G, then stretches up to A: the banjo bouncing on his knee.",
                   question: "Who sang Oh! Susanna on the way to California?", options: ["Gold miners", "Astronauts", "Pirates"], answer: 0,
                   lessonIDs: ["song-oh-susanna"]),
        MusicStory(id: "we-wish-you", name: "We Wish You a Merry Christmas", detail: "Traditional · England", era: .folk, year: 1800,
                   facts: ["It comes from the West Country of England, where carolers went door to door singing for treats.",
                           "The singers demand figgy pudding, a steamed pudding made with figs, and won't go until they get some!",
                           "It's in 3/4, so it swings like a waltz."],
                   listenFor: "Every line climbs one step higher than the last, then the end comes home to C.",
                   question: "What do the carolers demand?", options: ["Figgy pudding", "Hot chocolate", "Presents"], answer: 0,
                   lessonIDs: ["song-we-wish-you"]),
        MusicStory(id: "eine-kleine", name: "Mozart's Night Music", detail: "1787 · Vienna", era: .classical, year: 1787,
                   facts: ["Eine kleine Nachtmusik means “a little night music”. Mozart finished it in Vienna in 1787.",
                           "It wasn't published until 1827, decades after Mozart died.",
                           "Nobody knows who it was written for, or whether Mozart ever heard it played."],
                   listenFor: "The opening leaps up the G major chord like a rocket: G, D, G, B, D.",
                   question: "Eine kleine Nachtmusik means…", options: ["A little night music", "A big day song", "Night of the trolls"], answer: 0,
                   lessonIDs: ["song-eine-kleine"]),
        MusicStory(id: "burns", name: "Robert Burns", detail: "1759–1796 · Scotland", era: .folk, year: 1788,
                   facts: ["Scotland's national poet wrote Auld Lang Syne down in 1788, from an old song he'd heard.",
                           "“Auld lang syne” is Scots for “old long since”: the good old days.",
                           "Around the world, people link arms and sing it at midnight on New Year's Eve."],
                   listenFor: "Long-short, long-short: every dotted rhythm is a step in the dance.",
                   question: "When do people usually sing Auld Lang Syne?", options: ["New Year's Eve", "Birthdays", "Halloween"], answer: 0,
                   lessonIDs: ["song-auld-lang-syne"]),
        MusicStory(id: "deck-the-halls", name: "Deck the Halls", detail: "Traditional · Wales", era: .folk, year: 1550,
                   facts: ["The tune is Welsh and hundreds of years old. It began as a New Year's Eve song, Nos Galan.",
                           "The English Christmas words came much later, in the 1860s.",
                           "Fa-la-la is a nonsense refrain, like “la la la” in a pop chorus."],
                   listenFor: "The second half echoes the first: fa-la-la-la-la, la-la-la-la.",
                   question: "The Deck the Halls tune first came from…", options: ["Wales", "Russia", "Brazil"], answer: 0,
                   lessonIDs: ["song-deck-the-halls"]),
        MusicStory(id: "shanty", name: "Sea Shanties", detail: "1800s · at sea", era: .folk, year: 1840,
                   facts: ["Shanties were work songs. Sailors sang them to haul ropes together, in time.",
                           "In 2021 sea shanties went viral online, and millions of people learned them on their phones.",
                           "This one uses the Dorian mode, which gives it a minor, salty flavour."],
                   listenFor: "The same rhythm three times on A, then on G, like a crew heaving together.",
                   question: "Sea shanties helped sailors…", options: ["Work together in time", "Find treasure", "Fall asleep"], answer: 0,
                   lessonIDs: ["song-drunken-sailor"]),
        MusicStory(id: "beethoven-fifth", name: "Beethoven's Fifth", detail: "1808 · Vienna", era: .classical, year: 1808,
                   facts: ["Its first performance in 1808 was part of a concert about four hours long, in a freezing hall.",
                           "In World War II its short-short-short-long rhythm meant V for Victory: V in Morse code is dot-dot-dot-dash.",
                           "The four-note motif comes back again and again through the whole symphony."],
                   listenFor: "Short-short-short-LONG, then the same motif one step lower.",
                   question: "The famous motif goes…", options: ["Short-short-short-long", "Long-long-short", "Short-long-short-long"], answer: 0,
                   lessonIDs: ["song-fate"]),
        MusicStory(id: "leontovych", name: "Mykola Leontovych", detail: "1877–1921 · Ukraine", era: .modern, year: 1914,
                   facts: ["It began as Shchedryk, a Ukrainian New Year's song about a swallow bringing good luck.",
                           "English words came in 1936 and turned it into the Christmas favourite Carol of the Bells.",
                           "The same four-note motif repeats through the whole piece, like ringing bells."],
                   listenFor: "One motif passed from hand to hand: high, low, then higher still.",
                   question: "Shchedryk is a song about a…", options: ["Swallow", "Snowman", "Sleigh"], answer: 0,
                   lessonIDs: ["song-carol-of-the-bells"]),
        MusicStory(id: "korobeiniki", name: "Korobeiniki", detail: "1861 · Russia", era: .folk, year: 1861,
                   facts: ["The words come from an 1861 poem by Nikolay Nekrasov about peddlers selling goods from a box.",
                           "In 1989 it became the music of Tetris on the Game Boy, and the whole world learned it.",
                           "It's in a minor key yet full of energy: proof that minor isn't always sad."],
                   listenFor: "A motif steps down from E and climbs back up. Listen for that shape again and again.",
                   question: "Korobeiniki became world famous in…", options: ["A video game", "A movie", "A space mission"], answer: 0,
                   lessonIDs: ["song-korobeiniki"]),
        MusicStory(id: "vivaldi", name: "Antonio Vivaldi", detail: "1678–1741 · Italy", era: .baroque, year: 1725,
                   facts: ["The Four Seasons are four violin concertos, published in 1725. Spring is the first.",
                           "Each season came with a poem. In Spring you can hear birds singing and a thunderstorm.",
                           "Vivaldi was a priest nicknamed “the Red Priest” because of his red hair."],
                   listenFor: "Three repeated notes like a bird chirping, then a run back down.",
                   question: "Vivaldi's nickname was…", options: ["The Red Priest", "The Iron Duke", "The Piano Man"], answer: 0,
                   lessonIDs: ["song-spring"]),
        MusicStory(id: "morning-mood", name: "Grieg's Morning Mood", detail: "1875 · Norway", era: .romantic, year: 1876,
                   facts: ["Morning Mood is music for the play Peer Gynt, like In the Hall of the Mountain King.",
                           "It sounds like a Norwegian sunrise, but in the play the sun rises over the Moroccan desert.",
                           "A flute starts the tune and an oboe answers, passing it back and forth as the light grows."],
                   listenFor: "G, E, D, C, D, E: the sun peeks up, again and again.",
                   question: "In the play, the sun rises over…", options: ["A desert", "A city", "The sea"], answer: 0,
                   lessonIDs: ["song-morning-mood"]),
        MusicStory(id: "gruber", name: "Franz Xaver Gruber", detail: "1787–1863 · Austria", era: .romantic, year: 1818,
                   facts: ["Silent Night was first sung on Christmas Eve 1818 in Oberndorf, Austria, with just a guitar.",
                           "The story goes that the church organ was broken, so it was written for guitar.",
                           "In the Christmas truce of 1914, soldiers on both sides of World War I sang it."],
                   listenFor: "Long-short-long, rocking like a lullaby in two gentle beats.",
                   question: "Silent Night was first played on…", options: ["A guitar", "A drum", "A harp"], answer: 0,
                   lessonIDs: ["song-silent-night"]),
        MusicStory(id: "moonlight", name: "Beethoven's Moonlight", detail: "1801 · Vienna", era: .classical, year: 1801,
                   facts: ["Beethoven called it “Sonata quasi una fantasia”: a sonata like a fantasy.",
                           "The nickname came from a poet, after Beethoven died. He said it was like moonlight on a lake.",
                           "Beethoven dedicated it to Giulietta Guicciardi, one of his piano students."],
                   listenFor: "Three notes at a time, rolling slowly, like ripples on dark water.",
                   question: "Who gave the Moonlight Sonata its nickname?", options: ["A poet", "Beethoven", "A king"], answer: 0,
                   lessonIDs: ["song-moonlight"]),
        MusicStory(id: "greensleeves", name: "Greensleeves", detail: "1500s · England", era: .folk, year: 1580,
                   facts: ["Greensleeves was famous by 1580. Shakespeare mentions it in one of his plays.",
                           "Legend says Henry VIII wrote it. Historians doubt it: its style reached England after his time.",
                           "Other words were set to it too, like the carol What Child Is This?"],
                   listenFor: "In 6/8 the tune sways like a slow dance, with G sharp pulling home to A.",
                   question: "Legend says Greensleeves was written by…", options: ["Henry VIII", "Mozart", "Elvis"], answer: 0,
                   lessonIDs: ["song-greensleeves"]),
        MusicStory(id: "joplin", name: "Scott Joplin", detail: "c.1868–1917 · USA", era: .american, year: 1902,
                   facts: ["Joplin was the King of Ragtime. Ragtime means “ragged time”: syncopated rhythm.",
                           "The Entertainer came out in 1902. It was a hit all over again in 1973 thanks to the film The Sting.",
                           "His opera Treemonisha won a Pulitzer Prize in 1976, long after he died."],
                   listenFor: "The melody lands between the beats: that's the rag in ragtime.",
                   question: "Ragtime gets its name from…", options: ["Ragged, syncopated rhythm", "Old clothes", "A town called Rag"], answer: 0,
                   lessonIDs: ["song-entertainer"]),
        MusicStory(id: "boogie-woogie", name: "Boogie-Woogie", detail: "1920s–1940s · USA", era: .american, year: 1928,
                   facts: ["Boogie-woogie is a blues piano style with a rolling left hand that never stops walking.",
                           "It took off in the 1920s and filled dance halls in the 1930s and 40s.",
                           "That driving left hand fed straight into rock and roll in the 1950s."],
                   listenFor: "The left hand walks C, E, G, A every bar while the right hand stabs on the and of 4.",
                   question: "In boogie-woogie the busiest hand is usually the…", options: ["Left hand", "Right hand", "Neither"], answer: 0,
                   lessonIDs: ["song-level-up"]),
        MusicStory(id: "blues", name: "The Blues", detail: "around 1900 · USA", era: .american, year: 1903,
                   facts: ["The blues grew from African American music in the Deep South around 1900.",
                           "W. C. Handy, called the Father of the Blues, published hit blues songs from 1912.",
                           "Rock and roll took the 12-bar blues and turned it up: Johnny B. Goode (1958) is a 12-bar blues."],
                   listenFor: "The riff moves to F at bar 5 and G at bar 9: the 12-bar road map.",
                   question: "The blues grew up in…", options: ["The American South", "Ancient Rome", "Antarctica"], answer: 0,
                   lessonIDs: ["song-riff-machine"]),
        MusicStory(id: "fifties", name: "The 50s Progression", detail: "1950s · USA", era: .modern, year: 1955,
                   facts: ["C, Am, F, G (I–vi–IV–V) was everywhere in 1950s doo-wop, so it's called the 50s progression.",
                           "Stand by Me (1961) is built on it, and so are countless ballads since.",
                           "Doo-wop groups sang close harmonies on street corners, voices in place of instruments."],
                   listenFor: "Four chords that feel like home, then the hook rises to the high C.",
                   question: "C, Am, F, G is nicknamed the…", options: ["50s progression", "Blues scale", "Royal road"], answer: 0,
                   lessonIDs: ["song-hometown-lights"]),
        MusicStory(id: "synth", name: "The Synthesizer", detail: "1964 · USA", era: .modern, year: 1964,
                   facts: ["Robert Moog built one of the first popular synthesizers in 1964, making sound from electricity.",
                           "In the 1980s, synth-pop bands built whole songs from synthesizers and drum machines.",
                           "Most synthesizers are played from a piano keyboard, so what you learn here works on them too."],
                   listenFor: "Each riff starts on the and, half a beat late: that's what makes it groove.",
                   question: "Synthesizers make their sound from…", options: ["Electricity", "Strings", "Air"], answer: 0,
                   lessonIDs: ["song-neon-nights"]),
        MusicStory(id: "four-chords", name: "The Four-Chord Loop", detail: "1970s–today", era: .modern, year: 1970,
                   facts: ["I–V–vi–IV is under Let It Be (1970) and Don't Stop Believin' (1981), among many others.",
                           "In 2009 a comedy band played more than 30 hits over the same four chords to show how common it is.",
                           "Start it on vi (Am, F, C, G) and the same chords sound moody instead of sunny."],
                   listenFor: "The chords barely move under your hand: inversions keep it smooth.",
                   question: "Start the loop on vi and it sounds…", options: ["Moodier", "Faster", "Out of tune"], answer: 0,
                   lessonIDs: ["song-sunset-drive", "song-four-chords"]),
        MusicStory(id: "pachelbel", name: "Johann Pachelbel", detail: "1653–1706 · Germany", era: .baroque, year: 1680,
                   facts: ["His Canon was almost forgotten for about 250 years. A recording in 1968 made it world famous.",
                           "He taught Bach's big brother, who then taught young Johann Sebastian Bach.",
                           "A canon is a tune that chases itself: the same melody starts again and again, overlapping."],
                   listenFor: "The bass walks down a step at a time, over and over, while the tune floats above.",
                   question: "Pachelbel's Canon became world famous after…", options: ["A 1968 recording", "A video game", "His funeral"], answer: 0,
                   lessonIDs: ["song-canon"]),
        MusicStory(id: "bach", name: "Johann Sebastian Bach", detail: "1685–1750 · Germany", era: .baroque, year: 1722,
                   facts: ["As a young man he walked about 400 km (250 miles) to hear a famous organist play.",
                           "He had 20 children, and several became composers too.",
                           "His Prelude in C opens a book of 24 preludes and fugues, one in every major and minor key."],
                   listenFor: "Every bar is one chord, broken into the same flowing pattern.",
                   question: "Bach once walked 400 km to…", options: ["Hear an organist", "Buy a piano", "Escape a war"], answer: 0,
                   lessonIDs: ["song-prelude-in-c"]),
        MusicStory(id: "petzold", name: "Christian Petzold", detail: "1677–1733 · Germany", era: .baroque, year: 1725,
                   facts: ["For about 250 years everyone thought Bach wrote this minuet. In the 1970s scholars found it was Petzold's.",
                           "It was copied into a notebook of pieces Bach gave his wife, Anna Magdalena. That's how the mix-up began.",
                           "A minuet is an elegant dance in 3/4. People danced it in small, neat steps."],
                   listenFor: "Count ONE two three: the strong first beat is the dancer's step.",
                   question: "Who did people think wrote the Minuet in G?", options: ["Mozart", "Bach", "Beethoven"], answer: 1,
                   lessonIDs: ["29-minuet-in-g", "30-minuet-together"]),
        MusicStory(id: "mozart", name: "Wolfgang Amadeus Mozart", detail: "1756–1791 · Austria", era: .classical, year: 1781,
                   facts: ["Twinkle Twinkle's tune is an old French song. Mozart wrote 12 variations on it.",
                           "He toured Europe performing when he was six years old.",
                           "The same tune is used for the ABC song and Baa Baa Black Sheep."],
                   listenFor: "Each half of the tune climbs up, then steps back down.",
                   question: "Mozart wrote 12 variations on the tune of…", options: ["Twinkle Twinkle", "Jingle Bells", "Frère Jacques"], answer: 0,
                   lessonIDs: ["13-twinkle-together"]),
        MusicStory(id: "beethoven", name: "Ludwig van Beethoven", detail: "1770–1827 · Germany", era: .classical, year: 1810,
                   facts: ["He was almost completely deaf when he wrote Ode to Joy, for his Ninth Symphony in 1824.",
                           "The story goes that at the first performance someone had to turn him around to see the crowd cheering.",
                           "Für Elise was only published 40 years after he died. Nobody is sure who Elise was.",
                           "Ode to Joy is now the anthem of the European Union."],
                   listenFor: "Ode to Joy moves almost only by step: that's why it's so easy to sing.",
                   question: "When Beethoven wrote Ode to Joy, he was…", options: ["Seven years old", "Almost deaf", "Living in America"], answer: 1,
                   lessonIDs: ["06-ode-to-joy", "12-ode-to-joy-together", "song-fur-elise"]),
        MusicStory(id: "grieg", name: "Edvard Grieg", detail: "1843–1907 · Norway", era: .romantic, year: 1875,
                   facts: ["In the Hall of the Mountain King was music for a play about trolls, Peer Gynt.",
                           "Grieg grumbled in a letter that this piece was too Norwegian and he couldn't bear to listen to it. Now it's his most famous tune.",
                           "He was very short, about 1.5 m, and wanted Norway's folk music to be heard around the world."],
                   listenFor: "It starts quiet and sneaky, then gets faster and louder until the trolls explode.",
                   question: "The Mountain King's hall is full of…", options: ["Trolls", "Pirates", "Robots"], answer: 0,
                   lessonIDs: ["song-mountain-king"]),
        MusicStory(id: "pierpont", name: "James Lord Pierpont", detail: "1822–1893 · USA", era: .american, year: 1857,
                   facts: ["Jingle Bells was published in 1857 as “One Horse Open Sleigh”.",
                           "In 1965 it was the first song played in space: two astronauts played it on a harmonica and bells.",
                           "It never mentions Christmas. It's about a sleigh race."],
                   listenFor: "The chorus repeats E-E-E: three jingles in a row.",
                   question: "Jingle Bells was the first song ever played…", options: ["On the radio", "In space", "On TV"], answer: 1,
                   lessonIDs: ["28-jingle-bells", "song-jingle-bells-easy"]),
        MusicStory(id: "hill-sisters", name: "Mildred and Patty Hill", detail: "1893 · Kentucky, USA", era: .american, year: 1893,
                   facts: ["Two sisters, both teachers, wrote the tune for a classroom song called “Good Morning to All”.",
                           "People later sang it with birthday words, and it became one of the most-sung songs in the world.",
                           "For decades a company charged money to use it. In 2015 a US court ruled that copyright wasn't valid."],
                   listenFor: "The big leap up near the end is the moment everyone sings the name.",
                   question: "Happy Birthday started out as a song for…", options: ["A school classroom", "A king", "A film"], answer: 0,
                   lessonIDs: ["song-happy-birthday"]),
        MusicStory(id: "amazing-grace", name: "Amazing Grace", detail: "Words 1779 · Tune 1835", era: .american, year: 1835,
                   facts: ["The words were written by John Newton, a former slave-ship captain who came to fight against slavery.",
                           "The tune is an American folk melody called “New Britain”. Words and tune were joined in 1835.",
                           "It's one of the most recorded songs ever."],
                   listenFor: "In 3/4 it sways like a slow waltz. Let the long notes sing.",
                   question: "The words of Amazing Grace were written by…", options: ["A former ship captain", "A king", "Mozart"], answer: 0,
                   lessonIDs: ["song-amazing-grace"]),
        MusicStory(id: "saints", name: "When the Saints", detail: "African-American spiritual", era: .american, year: 1896,
                   facts: ["It began as a spiritual, a religious song from African-American communities.",
                           "In New Orleans, bands played it in street parades.",
                           "Louis Armstrong's 1938 recording made it one of the most famous jazz tunes ever."],
                   listenFor: "Every phrase starts after a rest: the band takes a breath, then marches in.",
                   question: "Which jazz star made When the Saints famous?", options: ["Louis Armstrong", "Bach", "Elvis"], answer: 0,
                   lessonIDs: ["song-saints"]),
        MusicStory(id: "yankee-doodle", name: "Yankee Doodle", detail: "1700s · America", era: .folk, year: 1775,
                   facts: ["British soldiers first sang it to make fun of American colonists.",
                           "During the American Revolution the Americans turned it into their own proud song.",
                           "It's the state song of Connecticut."],
                   listenFor: "Quick quarter notes that never stop marching.",
                   question: "Yankee Doodle was first sung to…", options: ["Make fun of colonists", "Celebrate a king", "Sell candy"], answer: 0,
                   lessonIDs: ["song-yankee-doodle"]),
        MusicStory(id: "au-clair", name: "Au Clair de la Lune", detail: "1700s · France", era: .folk, year: 1780,
                   facts: ["A French folk song: “By the light of the moon”.",
                           "A recording of it from 1860 is one of the oldest recordings of a human voice ever found, made 17 years before Edison's phonograph.",
                           "That recording was only rediscovered and played back in 2008."],
                   listenFor: "The first line is just C-C-C-D-E-D: perfect for five fingers.",
                   question: "A recording of Au Clair de la Lune from 1860 is…", options: ["One of the oldest voice recordings", "Lost forever", "Sung by a robot"], answer: 0,
                   lessonIDs: ["18-au-clair-de-la-lune", "27-au-clair-together"]),
        MusicStory(id: "frere-jacques", name: "Frère Jacques", detail: "1700s · France", era: .folk, year: 1780,
                   facts: ["It's a round: one group starts, another begins the same tune a few bars later, and it fits.",
                           "The composer Gustav Mahler put it in his First Symphony in 1888, slowed down and in a minor key.",
                           "It's about a monk who sleeps through the morning bells."],
                   listenFor: "Each little phrase is played twice.",
                   question: "Mahler turned Frère Jacques into…", options: ["A sad minor-key march", "A pop song", "A national anthem"], answer: 0,
                   lessonIDs: ["19-frere-jacques"]),
        MusicStory(id: "mary-lamb", name: "Mary Had a Little Lamb", detail: "1830 · USA", era: .american, year: 1830,
                   facts: ["The poem by Sarah Josepha Hale was based on a real girl whose lamb followed her to school.",
                           "In 1877 Thomas Edison recited it to test his new phonograph: the first words ever recorded and played back.",
                           "Sarah Hale also campaigned to make Thanksgiving a national holiday."],
                   listenFor: "Lots of repeated notes: E-E-E, D-D-D.",
                   question: "Edison used Mary Had a Little Lamb to test…", options: ["The phonograph", "The light bulb", "The telephone"], answer: 0,
                   lessonIDs: ["17-mary-had-a-little-lamb"]),
        MusicStory(id: "row-row", name: "Row, Row, Row Your Boat", detail: "1852 · USA", era: .american, year: 1852,
                   facts: ["First published in 1852, it's one of the most famous rounds in English.",
                           "Up to four groups can sing it at once, each starting two bars apart.",
                           "Its lilting 6/8 rhythm sounds like oars pulling through water."],
                   listenFor: "Two big swings in every bar: ROW, row, ROW…",
                   question: "A round is when…", options: ["Groups start the same tune at different times", "Everyone sings in a circle", "The tune goes backwards"], answer: 0,
                   lessonIDs: ["song-row-row"]),
        MusicStory(id: "lightly-row", name: "Lightly Row", detail: "1800s · Germany", era: .folk, year: 1840,
                   facts: ["In German it's “Hänschen klein”, about a boy setting off into the world.",
                           "It's one of the first pieces in many famous beginner books, including the Suzuki method.",
                           "Millions of young musicians have started with this exact tune."],
                   listenFor: "G-E-E, F-D-D: the tune steps down in little skips.",
                   question: "Lightly Row comes from…", options: ["Germany", "Japan", "Brazil"], answer: 0,
                   lessonIDs: ["song-lightly-row"]),
        MusicStory(id: "hot-cross-buns", name: "Hot Cross Buns", detail: "1700s · England", era: .folk, year: 1733,
                   facts: ["It started as a street cry: bakers sang it to sell buns in London.",
                           "Hot cross buns were sold on Good Friday, the Friday before Easter.",
                           "With only three notes, it's often the first tune on a new instrument."],
                   listenFor: "Just three notes: E, D, C.",
                   question: "Hot Cross Buns began as…", options: ["A baker's street cry", "A royal anthem", "A dance"], answer: 0,
                   lessonIDs: ["04-hot-cross-buns"]),
    ]
}
