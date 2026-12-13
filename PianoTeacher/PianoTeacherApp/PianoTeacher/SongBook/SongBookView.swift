import PianoEar
import PianoLessons
import SwiftData
import SwiftUI

// The Song Book: type the chords of any song and play it. Starter charts
// come built in; the family adds their own favourites.

/// A chart the family saved.
@Model
final class SongChart {
    var chartID: UUID
    var title: String
    var chords: String
    var tempo: Int
    var createdAt: Date
    var profileID: UUID?

    init(title: String, chords: String, tempo: Int, profileID: UUID?) {
        self.chartID = UUID()
        self.title = title
        self.chords = chords
        self.tempo = tempo
        self.createdAt = Date()
        self.profileID = profileID
    }
}

/// What a practice or jam screen needs (a starter or a saved chart).
struct ChartSpec: Hashable {
    var id: String
    var title: String
    var chords: String
    var tempo: Int

    init(id: String, title: String, chords: String, tempo: Int) {
        self.id = id; self.title = title; self.chords = chords; self.tempo = tempo
    }

    init(_ starter: StarterChart) {
        self.init(id: starter.id, title: starter.title, chords: starter.chords, tempo: starter.tempo)
    }

    init(_ chart: SongChart) {
        self.init(id: chart.chartID.uuidString, title: chart.title, chords: chart.chords, tempo: chart.tempo)
    }
}

/// A row of chord chips, the way a chord chart reads.
struct ChordChips: View {
    let chords: [ChordSymbol]
    var unknown: [String] = []
    var limit = 12

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(chords.prefix(limit).enumerated()), id: \.offset) { _, c in
                Text(c.name)
                    .font(.system(.subheadline, design: .rounded).weight(.bold))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .glassCapsule()
            }
            if chords.count > limit {
                Text("+\(chords.count - limit)").font(.subheadline.bold()).foregroundStyle(.secondary)
            }
            ForEach(unknown, id: \.self) { u in
                Text(u)
                    .font(.subheadline.bold())
                    .strikethrough()
                    .foregroundStyle(.red)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .glassCapsule(tint: .red)
            }
        }
    }
}

struct SongBookView: View {
    @Binding var path: [Route]
    @Environment(PlayerState.self) private var player
    @Query(sort: \SongChart.createdAt, order: .reverse) private var charts: [SongChart]
    @State private var editing: SongChart?
    @State private var creating = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                if !charts.isEmpty {
                    section("Our songs", symbol: "heart.fill", tint: .pink)
                    ForEach(charts) { chart in
                        ChartRow(spec: ChartSpec(chart),
                                 detail: "Added \(chart.createdAt.formatted(date: .abbreviated, time: .omitted))",
                                 practice: { path.append(.chartPractice(ChartSpec(chart))) },
                                 jam: { path.append(.jam(ChartSpec(chart))) },
                                 edit: { editing = chart })
                    }
                }
                section("Starter charts", symbol: "sparkles", tint: .yellow)
                ForEach(ChordCharts.starters) { s in
                    ChartRow(spec: ChartSpec(s), detail: s.detail,
                             practice: { path.append(.chartPractice(ChartSpec(s))) },
                             jam: { path.append(.jam(ChartSpec(s))) },
                             edit: nil)
                }
            }
            .padding(32)
        }
        .screenBackground(player.tint)
        .navigationTitle("Song Book")
        .sheet(isPresented: $creating) { ChartEditor(chart: nil) }
        .sheet(item: $editing) { chart in ChartEditor(chart: chart) }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Label("Song Book", systemImage: "book.fill")
                    .font(.display(52))
                    .foregroundStyle(LinearGradient(colors: [.purple, .pink, .orange], startPoint: .leading, endPoint: .trailing))
                Text("Play any song you love. Search “song name chords”, type the chords in, and I'll show you every key.")
                    .font(.title3.weight(.semibold)).foregroundStyle(.secondary)
                Text("Practice: I listen and check each chord.  Jam: put the real song on a speaker and play along.")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                creating = true
            } label: {
                Label("Add a song", systemImage: "plus").font(.title3.bold())
            }
            .glassButton(prominent: true, tint: .pink)
        }
    }

    private func section(_ title: String, symbol: String, tint: Color) -> some View {
        Label(title, systemImage: symbol).font(.title2.bold()).foregroundStyle(tint)
    }
}

private struct ChartRow: View {
    let spec: ChartSpec
    let detail: String
    let practice: () -> Void
    let jam: () -> Void
    let edit: (() -> Void)?

    var body: some View {
        let parsed = ChordCharts.parse(spec.chords)
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Text(spec.title).font(.title2.bold())
                    Text("\(spec.tempo) bpm").font(.caption.bold()).foregroundStyle(.secondary)
                }
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
                ChordChips(chords: parsed.chords, unknown: parsed.unknown)
            }
            Spacer(minLength: 12)
            if let edit {
                Button(action: edit) { Image(systemName: "pencil").font(.title3.bold()) }
                    .glassButton()
                    .accessibilityLabel("Edit")
            }
            Button(action: practice) { Label("Practice", systemImage: "ear").font(.headline) }
                .glassButton(tint: .blue)
                .disabled(parsed.chords.isEmpty)
            Button(action: jam) { Label("Jam", systemImage: "play.fill").font(.headline) }
                .glassButton(prominent: true, tint: .orange)
                .disabled(parsed.chords.isEmpty)
        }
        .padding(20)
        .glassPanel(cornerRadius: 26)
    }
}

// MARK: - Editor

struct ChartEditor: View {
    let chart: SongChart?
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(PlayerState.self) private var player
    @State private var title = ""
    @State private var chords = ""
    @State private var tempo = 90
    @State private var confirmDelete = false

    var body: some View {
        let parsed = ChordCharts.parse(chords)
        NavigationStack {
            Form {
                Section("Song") {
                    TextField("Song name", text: $title)
                        .font(.title3)
                    Stepper("Tempo: \(tempo) beats per minute", value: $tempo, in: 50...180, step: 2)
                }
                Section {
                    TextEditor(text: $chords)
                        .font(.system(.title3, design: .monospaced))
                        .frame(minHeight: 140)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    HStack {
                        Button {
                            transpose(-1)
                        } label: { Label("Down", systemImage: "arrow.down") }
                        Button {
                            transpose(1)
                        } label: { Label("Up", systemImage: "arrow.up") }
                        Spacer()
                        Text("Move every chord up or down to match the recording.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.bordered)
                } header: {
                    Text("Chords")
                } footer: {
                    Text("Type chords with spaces or bar lines: C G Am F. Minor is m (Am), sevenths are 7 (G7, Cmaj7, Dm7), slash chords work too (D/F#). Write x2 after a line to repeat it.")
                }
                Section("What I read") {
                    if parsed.chords.isEmpty && parsed.unknown.isEmpty {
                        Text("Start typing chords above.").foregroundStyle(.secondary)
                    } else {
                        ScrollView(.horizontal, showsIndicators: false) {
                            ChordChips(chords: parsed.chords, unknown: parsed.unknown, limit: 40)
                        }
                        if !parsed.unknown.isEmpty {
                            Label("I couldn't read the red ones. Check the spelling.", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                        if parsed.chords.contains(where: \.simplified) {
                            Label("Some fancy chords are simplified to their core so they're easier to play.", systemImage: "wand.and.stars")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if chart != nil {
                    Section {
                        Button("Delete this song", role: .destructive) { confirmDelete = true }
                    }
                }
            }
            .navigationTitle(chart == nil ? "Add a song" : "Edit song")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty || parsed.chords.isEmpty)
                }
            }
            .confirmationDialog("Delete \(title)?", isPresented: $confirmDelete) {
                Button("Delete", role: .destructive) {
                    if let chart { modelContext.delete(chart) }
                    try? modelContext.save()
                    dismiss()
                }
            }
        }
        .onAppear {
            if let chart {
                title = chart.title
                chords = chart.chords
                tempo = chart.tempo
            }
        }
    }

    private func transpose(_ by: Int) {
        let parsed = ChordCharts.parse(chords)
        guard parsed.unknown.isEmpty, !parsed.chords.isEmpty else { return }
        chords = ChordCharts.text(parsed.chords.map { $0.transposed(by) })
    }

    private func save() {
        let name = title.trimmingCharacters(in: .whitespaces)
        if let chart {
            chart.title = name
            chart.chords = chords
            chart.tempo = tempo
        } else {
            modelContext.insert(SongChart(title: name, chords: chords, tempo: tempo, profileID: player.currentID))
        }
        try? modelContext.save()
        dismiss()
    }
}
