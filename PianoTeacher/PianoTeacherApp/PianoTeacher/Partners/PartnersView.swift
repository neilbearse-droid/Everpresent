import PianoLessons
import SwiftData
import SwiftUI

/// Piano Partners: pick a partner (the other kid, or a grown-up), who takes
/// the top part, and a duet. Both players' results are saved.
struct PartnersView: View {
    @Binding var path: [Route]
    @Environment(PlayerState.self) private var player
    @Query(sort: \Profile.createdAt) private var profiles: [Profile]
    @Query private var results: [LessonResult]
    @State private var partnerKey: String = ""
    @State private var meOnTop = true

    private var others: [Profile] { profiles.filter { $0.profileID != player.currentID } }

    private var partner: DuetPartner {
        if let p = others.first(where: { $0.profileID.uuidString == partnerKey }) ?? (partnerKey == "grownup" ? nil : others.first) {
            return DuetPartner(profileID: p.profileID, name: p.name, tint: p.color, meOnTop: meOnTop)
        }
        return DuetPartner(profileID: nil, name: "Grown-up", tint: .gray, meOnTop: meOnTop)
    }
    private var myName: String { player.name ?? "You" }

    var body: some View {
        let p = partner
        let top = meOnTop ? (myName, player.tint) : (p.name, p.tint)
        let bottom = meOnTop ? (p.name, p.tint) : (myName, player.tint)
        HStack(alignment: .top, spacing: 28) {
            VStack(spacing: 18) {
                Pip(mood: .cheering, size: 130)
                SpeechBubble(text: Duets.intro(top: top.0, bottom: bottom.0)).font(.title3)
                VStack(alignment: .leading, spacing: 14) {
                    Text("PLAY WITH").font(.caption.weight(.heavy)).foregroundStyle(.secondary)
                    Picker("Partner", selection: $partnerKey) {
                        ForEach(others) { o in Text(o.name).tag(o.profileID.uuidString) }
                        Text("A grown-up").tag("grownup")
                    }
                    .pickerStyle(.segmented)
                    SeatCard(top: top, bottom: bottom) {
                        withAnimation(.snappy) { meOnTop.toggle() }
                    }
                    Text("Sit side by side. The top part sits on the right, the bottom part on the left.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .padding(20)
                .glassPanel(cornerRadius: 28)
                Spacer(minLength: 0)
            }
            .frame(width: 400)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Duets").font(.display(34))
                        Spacer()
                        Text("\(teamDuets) played together").font(.headline).foregroundStyle(.secondary)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 14)], spacing: 14) {
                        ForEach(Duets.all) { duet in
                            DuetCard(duet: duet, best: best(duet.id), tint: player.tint) {
                                go(.learn(duet.id))
                            } play: {
                                go(.play(duet.id, 75))
                            }
                        }
                    }
                }
                .padding(.bottom, 40)
            }
            .scrollIndicators(.hidden)
        }
        .padding(28)
        .screenBackground(player.tint)
        .navigationTitle("Piano Partners")
        .onAppear {
            if partnerKey.isEmpty { partnerKey = others.first?.profileID.uuidString ?? "grownup" }
            if let existing = player.partner { meOnTop = existing.meOnTop }
        }
    }

    private func go(_ route: Route) {
        player.partner = partner
        path.append(route)
    }

    /// Duets this pair has finished.
    private var teamDuets: Int {
        results.filter { player.owns($0.profileID) && $0.mode == "duet" && $0.partner == partner.name && $0.stars > 0 }.count
    }

    private func best(_ id: String) -> Int {
        results.filter { player.owns($0.profileID) && $0.lessonID == id && $0.mode == "duet" && $0.partner == partner.name }
            .map(\.stars).max() ?? 0
    }
}

/// Who plays which part; tap to swap.
private struct SeatCard: View {
    let top: (String, Color)
    let bottom: (String, Color)
    let swap: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            seat(bottom, "BOTTOM PART", "Left side · low notes")
            Button(action: swap) {
                Image(systemName: "arrow.left.arrow.right").font(.title2.bold())
            }
            .glassButton()
            .voiceButton("Swap", action: swap)
            seat(top, "TOP PART", "Right side · the tune")
        }
    }

    private func seat(_ who: (String, Color), _ label: String, _ detail: String) -> some View {
        VStack(spacing: 4) {
            Text(label).font(.caption2.weight(.heavy)).foregroundStyle(.secondary)
            Text(who.0).font(.title3.bold()).lineLimit(1)
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .glassPanel(cornerRadius: 18, tint: who.1)
    }
}

private struct DuetCard: View {
    let duet: Lesson
    let best: Int
    let tint: Color
    let learn: () -> Void
    let play: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(duet.title.replacingOccurrences(of: " (duet)", with: "")).font(.title3.bold()).lineLimit(1)
                Spacer()
                if best > 0 { StarsView(count: best, size: 18) }
            }
            Text(duet.summary).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            HStack(spacing: 10) {
                Button("Step by step", systemImage: "book.fill", action: learn).glassButton()
                Button("In time", systemImage: "metronome.fill", action: play).glassButton(prominent: true, tint: tint)
            }
            .font(.headline)
        }
        .padding(18)
        .glassPanel(cornerRadius: 24)
    }
}

/// Shown above the music in a duet: who plays which part.
struct DuetLegend: View {
    let partner: DuetPartner
    @Environment(PlayerState.self) private var player

    var body: some View {
        let me = (player.name ?? "You", player.tint)
        let them = (partner.name, partner.tint)
        let top = partner.meOnTop ? me : them
        let bottom = partner.meOnTop ? them : me
        HStack(spacing: 10) {
            Label("\(top.0): top part", systemImage: "arrow.up").padding(.horizontal, 14).padding(.vertical, 6).glassCapsule(tint: top.1)
            Label("\(bottom.0): bottom part", systemImage: "arrow.down").padding(.horizontal, 14).padding(.vertical, 6).glassCapsule(tint: bottom.1)
        }
        .font(.subheadline.bold())
    }
}

/// Saves a duet result for both players (mode "duet").
enum DuetResults {
    static func save(_ mine: LessonResult, partner: DuetPartner, me: String?, in context: ModelContext) {
        mine.mode = "duet"
        mine.xp = mine.stars > 0 ? Duets.xp : 0
        mine.partner = partner.name
        guard let id = partner.profileID else { return }
        let theirs = LessonResult(lessonID: mine.lessonID, playedAt: mine.playedAt, stars: mine.stars, accuracy: mine.accuracy,
                                  wrongAttempts: mine.wrongAttempts, seconds: mine.seconds, profileID: id,
                                  mode: "duet", tempoPercent: mine.tempoPercent, xp: mine.xp)
        theirs.partner = me ?? ""
        context.insert(theirs)
    }
}
