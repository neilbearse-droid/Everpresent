import Foundation

// Music history: who wrote each song, when, and why it matters. Every song
// lesson opens with a short story card and ends with one quick question
// about it (retrieval practice). Finishing a song collects its card for the
// Time Machine, a timeline from the Baroque to the 20th century.
//
// Facts are kept short, true and checkable. "The story goes" marks a famous
// tale that historians aren't sure of.

public enum Era: String, Sendable, CaseIterable, Identifiable {
    case baroque, classical, romantic, folk, american
    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .baroque: "Baroque"
        case .classical: "Classical"
        case .romantic: "Romantic"
        case .folk: "Folk tunes"
        case .american: "American songs"
        }
    }

    public var years: String {
        switch self {
        case .baroque: "1600–1750"
        case .classical: "1750–1820"
        case .romantic: "1820–1900"
        case .folk: "Centuries old"
        case .american: "1800s–1900s"
        }
    }

    public var blurb: String {
        switch self {
        case .baroque: "Busy, patterned music, often several tunes woven together. Harpsichords and organs."
        case .classical: "Clear tunes, balanced phrases, and the brand-new piano."
        case .romantic: "Big feelings, big stories, and national pride."
        case .folk: "Songs passed from person to person, long before anyone wrote down who made them."
        case .american: "Hymns, spirituals and parlour songs that grew into jazz and pop."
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
                   lessonIDs: ["28-jingle-bells"]),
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
