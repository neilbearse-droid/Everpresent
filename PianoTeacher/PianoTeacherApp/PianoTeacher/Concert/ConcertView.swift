import PianoLessons
import SwiftData
import SwiftUI

/// Family Concert Night: pick a date, choose each kid's pieces, print a
/// programme, then run the show. Each performer walks on to a full house of
/// Pip, Roo and Clyde, and the evening ends with a bow.
struct ConcertView: View {
    @Binding var path: [Route]
    @Environment(PlayerState.self) private var player
    @Query(sort: \Profile.createdAt) private var profiles: [Profile]
    @Query private var results: [LessonResult]
    @State private var plan: ConcertPlan?
    @State private var planning = false
    @State private var loaded = false
    @State private var cheer = 0

    var body: some View {
        Group {
            if let plan, !planning {
                ConcertShow(plan: binding(plan), path: $path, replan: { planning = true },
                            reset: { ConcertStore.save(nil); self.plan = nil; planning = true }) {
                    cheer += 1
                }
            } else {
                ConcertPlanner(profiles: profiles, results: results, existing: plan) { new in
                    ConcertStore.save(new)
                    withAnimation(.snappy) { plan = new; planning = false }
                    cheer += 1
                } cancel: {
                    if plan != nil { planning = false } else { path.removeLast() }
                }
            }
        }
        .padding(28)
        .screenBackground(.purple)
        .navigationTitle("Family Concert")
        .overlay { ConfettiBurst(trigger: cheer).allowsHitTesting(false) }
        .onAppear {
            if !loaded { plan = ConcertStore.load(); loaded = true }
            else { plan = ConcertStore.load() }
        }
    }

    private func binding(_ current: ConcertPlan) -> Binding<ConcertPlan> {
        Binding(get: { plan ?? current }, set: { plan = $0; ConcertStore.save($0) })
    }
}

/// Saved on the iPad as JSON. One concert at a time.
enum ConcertStore {
    private static let key = "familyConcert"

    static func load() -> ConcertPlan? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(ConcertPlan.self, from: data)
    }

    static func save(_ plan: ConcertPlan?) {
        guard let plan, let data = try? JSONEncoder().encode(plan) else {
            UserDefaults.standard.removeObject(forKey: key); return
        }
        UserDefaults.standard.set(data, forKey: key)
    }
}

// MARK: Planning

private struct ConcertPlanner: View {
    let profiles: [Profile]
    let results: [LessonResult]
    let existing: ConcertPlan?
    let save: (ConcertPlan) -> Void
    let cancel: () -> Void

    @State private var title = "Family Concert"
    @State private var date = Calendar.current.date(byAdding: .day, value: 7, to: Date()) ?? Date()
    @State private var chosen: [UUID: [String]] = [:]

    var body: some View {
        HStack(alignment: .top, spacing: 28) {
            VStack(spacing: 16) {
                AudienceRow(phase: .waiting, size: 74)
                SpeechBubble(text: "A real date to play for makes practice count. Pick two pieces each that you can play at full speed.")
                    .font(.title3)
                VStack(alignment: .leading, spacing: 10) {
                    TextField("Concert name", text: $title).font(.title2.bold()).textFieldStyle(.roundedBorder)
                    DatePicker("When", selection: $date, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                }
                .padding(18).glassPanel(cornerRadius: 22)
                Spacer(minLength: 0)
                HStack {
                    Button("Cancel", action: cancel).glassButton()
                    Button {
                        let performers = profiles.compactMap { p -> (id: String, name: String, pieces: [String])? in
                            let pieces = chosen[p.profileID] ?? []
                            return pieces.isEmpty ? nil : (p.profileID.uuidString, p.name, pieces)
                        }
                        save(ConcertPlan(title: title.isEmpty ? "Family Concert" : title, date: date,
                                         items: Concert.programme(performers)))
                    } label: {
                        Label("Make the programme", systemImage: "music.note.list").font(.title3.bold())
                            .frame(maxWidth: .infinity)
                    }
                    .glassButton(prominent: true, tint: .purple)
                    .disabled(chosen.values.allSatisfy(\.isEmpty))
                }
            }
            .frame(width: 380)

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if profiles.isEmpty {
                        ContentUnavailableView("Add a player first", systemImage: "person.2",
                                               description: Text("Concerts are built from each kid's polished pieces."))
                    }
                    ForEach(profiles) { p in performerCard(p) }
                }
            }
        }
        .onAppear(perform: prefill)
    }

    private func records(_ p: Profile) -> [PlayRecord] {
        results.filter { $0.profileID == p.profileID }.map(\.record)
    }

    private func performerCard(_ p: Profile) -> some View {
        let ready = Concert.suggestions(records(p), limit: 8)
        let picked = chosen[p.profileID] ?? []
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Circle().fill(p.color.gradient).frame(width: 30, height: 30)
                    .overlay(Text(String(p.name.prefix(1))).font(.headline).foregroundStyle(.white))
                Text(p.name).font(.title2.bold())
                Spacer()
                Text("\(picked.count) chosen").foregroundStyle(.secondary)
            }
            if ready.isEmpty {
                Text("No songs learned yet. Finish a song lesson and it shows up here.")
                    .foregroundStyle(.secondary)
            }
            ForEach(ready, id: \.self) { id in
                let on = picked.contains(id)
                Button {
                    var list = picked
                    if on { list.removeAll { $0 == id } } else { list.append(id) }
                    chosen[p.profileID] = list
                } label: {
                    HStack {
                        Image(systemName: on ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(on ? p.color : .secondary).font(.title3)
                        VStack(alignment: .leading) {
                            Text(LessonLibrary.lesson(id)?.title ?? id).font(.headline)
                            if let c = Concert.composer(of: id) { Text(c).font(.subheadline).foregroundStyle(.secondary) }
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(18)
        .glassPanel(cornerRadius: 22, tint: p.color)
    }

    private func prefill() {
        guard chosen.isEmpty else { return }
        if let existing {
            title = existing.title
            date = max(existing.date, Date())
            for p in profiles {
                chosen[p.profileID] = existing.items.filter { $0.performerID == p.profileID.uuidString }.map(\.pieceID)
            }
        } else {
            for p in profiles { chosen[p.profileID] = Array(Concert.suggestions(records(p), limit: 2)) }
        }
    }
}

// MARK: The show

private struct ConcertShow: View {
    @Binding var plan: ConcertPlan
    @Binding var path: [Route]
    let replan: () -> Void
    let reset: () -> Void
    let cheer: () -> Void
    @Environment(PlayerState.self) private var player
    @State private var pdf: URL?
    @State private var confirmClear = false
    @Query private var results: [LessonResult]
    /// Who was playing before the show: put back when each performer leaves the stage.
    @State private var host: UUID?
    /// The piece being performed right now, and when the performer walked on.
    @State private var onStage: (item: String, since: Date)?

    var body: some View {
        HStack(alignment: .top, spacing: 28) {
            VStack(spacing: 16) {
                countdown
                AudienceRow(phase: plan.isFinished ? .finale : .waiting, size: 74)
                SpeechBubble(text: line).font(.title3)
                Spacer(minLength: 0)
                if let pdf {
                    ShareLink(item: pdf, subject: Text(plan.title)) {
                        Label("Print the programme", systemImage: "printer").font(.title3.bold()).frame(maxWidth: .infinity)
                    }
                    .glassButton(prominent: true, tint: .purple)
                }
                HStack {
                    Button("Change", systemImage: "pencil", action: replan).glassButton()
                    Button("New concert", systemImage: "arrow.counterclockwise") { confirmClear = true }.glassButton()
                }
            }
            .frame(width: 380)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Programme").font(.display(34))
                    ForEach(Array(plan.items.enumerated()), id: \.element.id) { i, item in
                        row(i, item)
                    }
                }
            }
        }
        .onAppear {
            backstage()
            makePDF()
        }
        .onChange(of: plan) { makePDF() }
        .confirmationDialog("Start a new concert?", isPresented: $confirmClear) {
            Button("Start over", role: .destructive, action: reset)
        }
    }

    private var daysLeft: Int {
        let cal = Calendar.current
        return cal.dateComponents([.day], from: cal.startOfDay(for: Date()), to: cal.startOfDay(for: plan.date)).day ?? 0
    }

    private var countdown: some View {
        VStack(spacing: 4) {
            Text(plan.title).font(.title2.bold())
            Text(plan.date.formatted(date: .complete, time: .shortened)).foregroundStyle(.secondary)
            Text(daysLeft > 1 ? "\(daysLeft) days to go" : daysLeft == 1 ? "Tomorrow!" : daysLeft == 0 ? "Tonight! 🎟️" : "Showtime was \(-daysLeft) days ago")
                .font(.display(30))
        }
        .frame(maxWidth: .infinity)
        .padding(18)
        .glassPanel(cornerRadius: 24, tint: .purple)
    }

    private var line: String {
        if plan.isFinished { return "What a show! Take a bow, everyone. 👏" }
        if daysLeft > 0 { return "Practise your pieces at full speed in Play mode. On the night, tap a piece to walk on stage." }
        if let next = plan.next { return "Ladies and gentlemen… \(next.performer), playing \(next.pieceTitle)!" }
        return "Ready when you are."
    }

    private func row(_ i: Int, _ item: ConcertPlan.Item) -> some View {
        let isNext = plan.next?.id == item.id
        return HStack(spacing: 14) {
            Text("\(i + 1)").font(.display(28)).frame(width: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.pieceTitle).font(.title3.bold())
                Text([item.composer, item.performer].compactMap { $0 }.joined(separator: " · "))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if item.played {
                Button { set(item, played: false) } label: {
                    Label("Played", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                }
                .buttonStyle(.plain)
            } else {
                Button { set(item, played: true) } label: { Image(systemName: "checkmark") }
                    .glassButton()
                    .accessibilityLabel("Mark as played")
                Button { walkOn(item) } label: {
                    Label("Walk on", systemImage: "figure.wave").font(.headline)
                }
                .glassButton(prominent: isNext, tint: .purple)
                .voiceButton("Walk on", enabled: isNext) { walkOn(item) }
            }
        }
        .padding(16)
        .glassPanel(cornerRadius: 20, tint: isNext ? .purple : nil)
        .opacity(item.played ? 0.7 : 1)
    }

    /// The performer takes the stage: results from the performance are saved
    /// to them, not to whoever was holding the iPad.
    private func walkOn(_ item: ConcertPlan.Item) {
        if host == nil { host = player.currentID }
        if let id = UUID(uuidString: item.performerID) { player.currentID = id }
        onStage = (item.id, Date())
        path.append(.perform(item.pieceID, 100))
    }

    /// Back from the stage: tick the piece off only if it was actually played
    /// to the end, and hand the iPad back to whoever was running the show.
    private func backstage() {
        guard let stage = onStage else { return }
        onStage = nil
        if let item = plan.items.first(where: { $0.id == stage.item }) {
            let performer = UUID(uuidString: item.performerID)
            let played = results.contains {
                $0.lessonID == item.pieceID && $0.mode == "recital" && $0.playedAt >= stage.since
                    && (performer == nil || $0.profileID == performer)
            }
            if played { set(item, played: true) }
        }
        if let host { player.currentID = host }
        host = nil
    }

    private func set(_ item: ConcertPlan.Item, played: Bool) {
        guard let i = plan.items.firstIndex(where: { $0.id == item.id }) else { return }
        plan.items[i].played = played
        if plan.isFinished { cheer() }
    }

    private func makePDF() {
        let page = ProgrammePage(plan: plan).frame(width: 612)
        let renderer = ImageRenderer(content: page)
        let url = FileManager.default.temporaryDirectory.appending(path: "concert-programme.pdf")
        renderer.render { size, draw in
            var box = CGRect(origin: .zero, size: CGSize(width: 612, height: max(792, size.height)))
            guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { return }
            ctx.beginPDFPage(nil)
            ctx.translateBy(x: 0, y: box.height - size.height)
            draw(ctx)
            ctx.endPDFPage()
            ctx.closePDF()
        }
        pdf = url
    }
}

/// The printed programme: a classic concert-hall card.
struct ProgrammePage: View {
    let plan: ConcertPlan

    var body: some View {
        VStack(spacing: 18) {
            Text("♪ ♫ ♪").font(.system(size: 28))
            Text(plan.title).font(.system(size: 40, weight: .bold, design: .serif))
            Text(plan.date.formatted(date: .complete, time: .shortened))
                .font(.system(size: 16, design: .serif)).italic()
            Divider().padding(.horizontal, 80)
            Text("PROGRAMME").font(.system(size: 14, weight: .semibold, design: .serif)).tracking(4)
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(plan.items.enumerated()), id: \.element.id) { _, item in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(item.pieceTitle).font(.system(size: 18, weight: .semibold, design: .serif))
                            Spacer()
                            Text(item.performer).font(.system(size: 16, design: .serif))
                        }
                        if let c = item.composer {
                            Text(c).font(.system(size: 13, design: .serif)).italic().foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(.horizontal, 70)
            Divider().padding(.horizontal, 80)
            Text("Special guests in the front row: Pip, Roo and Clyde")
                .font(.system(size: 13, design: .serif)).italic()
            Text("Please hold your applause until the end of each piece. Cheering is encouraged.")
                .font(.system(size: 11, design: .serif)).foregroundStyle(.secondary)
        }
        .padding(.vertical, 60)
        .frame(maxWidth: .infinity)
        .background(.white)
        .foregroundStyle(.black)
    }
}
