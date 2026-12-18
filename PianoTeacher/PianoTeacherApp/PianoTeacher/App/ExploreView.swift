import PianoLessons
import SwiftUI

/// Everything beyond today's practice, lessons and the arcade, grouped by
/// what it's for so a kid can find it without scanning a wall of tiles.
struct ExploreView: View {
    @Binding var path: [Route]
    @Environment(PlayerState.self) private var player

    private struct Item: Identifiable {
        let title: String
        let subtitle: String
        let symbol: String
        let color: Color
        let route: Route
        var id: String { title }
    }

    private struct Shelf: Identifiable {
        let title: String
        let items: [Item]
        var id: String { title }
    }

    private var sections: [Shelf] {
        let holiday: [Item] = Carols.inSeason(Date())
            ? [Item(title: "Holiday Carols", subtitle: "Jingle Bells to Silent Night", symbol: "snowflake", color: .red, route: .carols)]
            : []
        return [
            Shelf(title: "Get better", items: [
                Item(title: "Pattern Coach", subtitle: "Practice made for your mistakes", symbol: "chart.bar.xaxis", color: .orange, route: .coach),
                Item(title: "Bug Hunt", subtitle: "Fix the bars that trip you up", symbol: "ladybug.fill", color: .red, route: .bugs),
                Item(title: "Loud & Soft", subtitle: "Play with feeling", symbol: "speaker.wave.3.fill", color: .cyan, route: .dynamics),
                Item(title: "Theory Workbook", subtitle: "This week's homework page", symbol: "pencil.and.list.clipboard", color: .brown, route: .theory),
                Item(title: "Practice Room", subtitle: "Any lesson, any speed", symbol: "music.note.list", color: .green, route: .lessons),
            ]),
            Shelf(title: "Perform", items: [
                Item(title: "Recital Prep", subtitle: "Get ready for the big day", symbol: "star.fill", color: .yellow, route: .recital),
                Item(title: "Family Concert", subtitle: "Plan a show at home", symbol: "music.mic", color: .purple, route: .concert),
                Item(title: "Then & Now", subtitle: "Hear how far you've come", symbol: "waveform.circle.fill", color: .pink, route: .thenAndNow),
            ]),
            Shelf(title: "Your music", items: holiday + [
                Item(title: "Song Book", subtitle: "Chords for songs you love", symbol: "book.fill", color: .teal, route: .songBook),
                Item(title: "My Pieces", subtitle: "Your teacher's sheet music", symbol: "doc.richtext.fill", color: .indigo, route: .myPieces),
                Item(title: "Note Sketch", subtitle: "Write notes with Apple Pencil", symbol: "pencil.and.scribble", color: .purple, route: .noteSketch),
                Item(title: "Melody Maker", subtitle: "Write your own tune", symbol: "music.quarternote.3", color: .mint, route: .melodyMaker),
                Item(title: "Piano Partners", subtitle: "Duets for two", symbol: "person.2.fill", color: .orange, route: .partners),
                Item(title: "Free Play", subtitle: "Play anything, see the notes", symbol: "sparkles", color: .blue, route: .freePlay),
                Item(title: "Your First Song", subtitle: "Middle C to a whole song in 5 minutes", symbol: "hand.wave.fill", color: .yellow, route: .firstSong),
            ]),
        ]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                Text("Explore").font(.display(44))
                ForEach(sections) { section in
                    VStack(alignment: .leading, spacing: 14) {
                        Text(section.title).font(.display(26))
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 16)], spacing: 16) {
                            ForEach(section.items) { item in tile(item) }
                        }
                    }
                }
            }
            .padding(36)
        }
        .scrollIndicators(.hidden)
        .screenBackground(player.tint)
        .navigationTitle("Explore")
    }

    private func tile(_ item: Item) -> some View {
        Button { path.append(item.route) } label: {
            HStack(spacing: 16) {
                ZStack {
                    Circle().fill(item.color.gradient).frame(width: 56, height: 56)
                    Image(systemName: item.symbol).font(.system(size: 24, weight: .semibold)).foregroundStyle(.white)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).font(.title3.bold()).foregroundStyle(.primary)
                    Text(item.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.headline).foregroundStyle(.tertiary)
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassPanel(cornerRadius: 26, tint: item.color.opacity(0.18), interactive: true)
        }
        .buttonStyle(PressScale())
    }
}
