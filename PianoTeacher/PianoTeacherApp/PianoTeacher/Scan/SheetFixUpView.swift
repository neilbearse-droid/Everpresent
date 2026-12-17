import PianoLessons
import SwiftUI

/// What the reader made of the photo, next to the photo itself. Tap a note
/// to pick it, then fix it with the buttons. Nothing is saved until the
/// grown-up taps Save.
struct SheetFixUpView: View {
    @Binding var path: [Route]
    let pages: [UIImage]
    let confidence: Double
    let startOver: () -> Void

    @Environment(EarSession.self) private var ear
    @Environment(PlayerState.self) private var player
    @State private var score: SheetScore
    @State private var selected: SheetScore.Ref?
    @State private var history: [SheetScore] = []
    @State private var confirmStartOver = false
    @State private var page = 0
    @State private var zoom = false
    @State private var askingClaude = false
    @State private var claudeError: String?
    @State private var needKey = false
    @State private var keyText = ""
    @State private var readByClaude = false
    @State private var saved = false
    @State private var saveError: String?

    init(path: Binding<[Route]>, pages: [UIImage], score: SheetScore, confidence: Double, startOver: @escaping () -> Void) {
        _path = path
        self.pages = pages
        self.confidence = confidence
        self.startOver = startOver
        _score = State(initialValue: score)
        _selected = State(initialValue: score.refs.first)
    }

    private var built: SheetScore.Built { score.lesson(id: "my-photo-preview") }

    var body: some View {
        HStack(alignment: .top, spacing: 22) {
            photo.frame(width: zoom ? 640 : 380)
            VStack(alignment: .leading, spacing: 14) {
                header
                summary
                scoreCard
                editor
                Spacer(minLength: 0)
            }
        }
        .padding(24)
        .onAppear { ear.acquire() }
        .onDisappear { ear.cancelDemo(); ear.release() }
        .alert("Claude couldn't read it", isPresented: Binding(get: { claudeError != nil }, set: { if !$0 { claudeError = nil } })) {
            Button("OK") { claudeError = nil }
        } message: { Text(claudeError ?? "") }
        .alert("Couldn't save", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button("OK") { saveError = nil }
        } message: { Text(saveError ?? "") }
        .sheet(isPresented: $needKey) { keySheet }
    }

    // MARK: - Photo

    private var photo: some View {
        VStack(spacing: 10) {
            if pages.indices.contains(page) {
                ScrollView([.horizontal, .vertical]) {
                    Image(uiImage: pages[page]).resizable().scaledToFit()
                        .frame(width: zoom ? 1300 : 380)
                }
                .background(.white, in: RoundedRectangle(cornerRadius: 18))
                .clipShape(RoundedRectangle(cornerRadius: 18))
            }
            HStack {
                if pages.count > 1 {
                    Button { page = max(0, page - 1) } label: { Image(systemName: "chevron.left") }.disabled(page == 0)
                    Text("Page \(page + 1) of \(pages.count)").font(.subheadline)
                    Button { page = min(pages.count - 1, page + 1) } label: { Image(systemName: "chevron.right") }.disabled(page == pages.count - 1)
                }
                Spacer()
                Button(zoom ? "Smaller" : "Zoom in", systemImage: zoom ? "minus.magnifyingglass" : "plus.magnifyingglass") {
                    withAnimation(.snappy) { zoom.toggle() }
                }
            }
            .glassButton()
        }
    }

    // MARK: - Top

    private var header: some View {
        HStack(spacing: 12) {
            TextField("Name of the piece", text: $score.title).font(.display(30))
            Button("Undo", systemImage: "arrow.uturn.backward") { undo() }
                .glassButton().disabled(history.isEmpty)
            Button("Start over", systemImage: "camera") {
                if history.isEmpty || saved { startOver() } else { confirmStartOver = true }
            }
            .glassButton()
            .confirmationDialog("Start over? Your fixes to this page will be lost.", isPresented: $confirmStartOver,
                                titleVisibility: .visible) {
                Button("Start over", role: .destructive) { startOver() }
                Button("Keep fixing", role: .cancel) {}
            }
            Button(saved ? "Saved" : "Save piece", systemImage: saved ? "checkmark.circle.fill" : "checkmark") { save() }
                .glassButton(prominent: true, tint: .green)
                .disabled(saved || !hasNotes)
                .voiceButton("Save piece", enabled: !saved && hasNotes) { save() }
        }
        .font(.headline)
    }

    private var summary: some View {
        let bars = score.measures.indices.filter { !score.problems(inBar: $0).isEmpty }
        return HStack(spacing: 14) {
            Label(readByClaude ? "Read by Claude" : "Read on this iPad", systemImage: readByClaude ? "sparkles" : "ipad")
                .font(.subheadline.bold())
            Picker("Time", selection: Binding(get: { score.timeSignature }, set: { v in record(); score.timeSignature = v })) {
                ForEach([[2, 4], [3, 4], [4, 4], [6, 8], [3, 8], [2, 2]], id: \.self) { Text("\($0[0])/\($0[1])").tag($0) }
            }
            Picker("Key", selection: Binding(get: { score.keySignature }, set: { v in record(); score.keySignature = v })) {
                ForEach(-4...4, id: \.self) { Text(Self.keyName($0)).tag($0) }
            }
            Stepper("\(Int(score.tempo)) bpm", value: $score.tempo, in: 40...160, step: 5).fixedSize()
            Spacer()
            if !pages.isEmpty {
                Button(askingClaude ? "Claude is reading…" : "Ask Claude to read it", systemImage: "sparkles") { askClaude() }
                    .glassButton(tint: .orange)
                    .disabled(askingClaude)
            }
        }
        .font(.subheadline)
        .overlay(alignment: .bottomLeading) {
            if !bars.isEmpty {
                Text("Check bar\(bars.count == 1 ? "" : "s") \(bars.prefix(6).map { String($0 + 1) }.joined(separator: ", ")): the beats don't add up.")
                    .font(.caption.bold()).foregroundStyle(.orange).offset(y: 18)
            } else if confidence < 0.6 && !readByClaude {
                Text("This page was hard to read. Check it carefully, or ask Claude.")
                    .font(.caption.bold()).foregroundStyle(.orange).offset(y: 18)
            }
        }
        .padding(.bottom, 14)
    }

    // MARK: - Score

    private var scoreCard: some View {
        let b = built
        let index = selected.flatMap { sel in b.refs.first { $0.value == sel }?.key }
        return ScoreView(layout: ScoreLayout(lesson: b.lesson),
                         states: index.map { [$0: .current] } ?? [:],
                         focusEvent: index,
                         onTap: { x, treble in pick(x: x, treble: treble, built: b) })
            .scorePaper()
            .frame(height: 280)
            .overlay(alignment: .topTrailing) {
                Text("Tap a note to fix it").font(.caption.bold()).padding(8).foregroundStyle(.secondary)
            }
    }

    private func pick(x: Double, treble: Bool, built: SheetScore.Built) {
        let layout = ScoreLayout(lesson: built.lesson)
        let hand: Hand = treble ? .right : .left
        let candidates = built.refs.filter { $0.value.hand == hand }
        let nearest = candidates.min { abs((layout.eventX[$0.key] ?? .infinity) - x) < abs((layout.eventX[$1.key] ?? .infinity) - x) }
        if let nearest, abs((layout.eventX[nearest.key] ?? .infinity) - x) < 4 { selected = nearest.value }
    }

    // MARK: - Editing

    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button { step(-1) } label: { Image(systemName: "chevron.left") }.glassButton()
                VStack(alignment: .leading, spacing: 2) {
                    if let s = selected {
                        Text("Bar \(s.measure + 1) · \(s.hand == .left ? "left hand" : "right hand")").font(.subheadline).foregroundStyle(.secondary)
                        Text(score.describe(s)).font(.title2.bold())
                    } else {
                        Text("Tap a note in the music").font(.title3)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button { step(1) } label: { Image(systemName: "chevron.right") }.glassButton()
                Button("Hear bar", systemImage: "speaker.wave.2.fill") { hearBar() }.glassButton(tint: player.tint)
            }
            .font(.title3)

            if let s = selected, let item = score.item(s) {
                Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                    GridRow {
                        tool("Higher", "arrow.up") { edit(.shift(1)) }.disabled(item.isRest)
                        tool("Lower", "arrow.down") { edit(.shift(-1)) }.disabled(item.isRest)
                        tool("Octave up", "arrow.up.to.line") { edit(.shift(12)) }.disabled(item.isRest)
                        tool("Octave down", "arrow.down.to.line") { edit(.shift(-12)) }.disabled(item.isRest)
                        tool("Add note on top", "plus.circle") { edit(.addAbove(item.isRest ? 0 : 4)) }
                        tool("Remove top note", "minus.circle") { edit(.removeTop) }.disabled(item.notes.count < 2)
                    }
                    GridRow {
                        tool("Shorter", "hare") { edit(.shorter) }.disabled(item.duration.shorter == nil)
                        tool("Longer", "tortoise") { edit(.longer) }.disabled(item.duration.longer == nil)
                        tool(item.dotted ? "Remove dot" : "Add dot", "circle.fill") { edit(.toggleDot) }
                        tool("Make it a rest", "pause") { edit(.makeRest) }.disabled(item.isRest)
                        tool("Copy after", "plus.square.on.square") { edit(.duplicate) }
                        tool("Delete", "trash") { edit(.delete) }
                    }
                    GridRow {
                        tool("Add a bar after", "plus.rectangle") { edit(.addBar) }
                        tool("Delete this bar", "xmark.rectangle") { edit(.deleteBar) }.disabled(score.measures.count < 2)
                        Color.clear.gridCellColumns(4).frame(height: 1)
                    }
                }
            }
            if !built.notes.isEmpty {
                Text(built.notes.joined(separator: " ")).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(18)
        .glassPanel(cornerRadius: 26)
    }

    private func tool(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.title3)
                Text(title).font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, minHeight: 50)
        }
        .glassButton()
    }

    private func edit(_ e: SheetScore.Edit) {
        guard let s = selected else { return }
        history.append(score)
        if history.count > 50 { history.removeFirst() }
        selected = score.apply(e, at: s)
        saved = false
    }

    private func record() {
        history.append(score)
        saved = false
    }

    private func undo() {
        guard let last = history.popLast() else { return }
        score = last
        if let s = selected, score.item(s) == nil { selected = score.refs.first }
    }

    private func step(_ by: Int) {
        let all = score.refs
        guard !all.isEmpty else { return }
        let i = selected.flatMap { all.firstIndex(of: $0) } ?? 0
        selected = all[max(0, min(all.count - 1, i + by))]
    }

    private func hearBar() {
        let m = selected?.measure ?? 0
        guard score.measures.indices.contains(m) else { return }
        var bar = score
        bar.measures = [score.measures[m]]
        let lesson = bar.lesson(id: "hear").lesson
        Task { await ear.demo(Teacher.demo(of: lesson, tempoScale: 0.9), then: []) }
    }

    // MARK: - Claude

    private func askClaude() {
        guard let key = APIKeyStore.key else { keyText = ""; needKey = true; return }
        askingClaude = true
        Task {
            do {
                var read = try await SheetReading.withClaude(pages, key: key)
                if read.title.isEmpty { read.title = score.title }
                history.append(score)
                score = read
                selected = score.refs.first
                readByClaude = true
                saved = false
            } catch {
                claudeError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            askingClaude = false
        }
    }

    private var keySheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Ask Claude to read it").font(.display(30))
            Text("Claude reads hard pages much better than the iPad can on its own. The photos are sent to Anthropic over the internet, and each page costs a few cents on your own Anthropic account.")
            Text("A grown-up needs to paste an API key from console.anthropic.com (Settings → API keys). It's stored in this iPad's Keychain, and you can change it in Grown-ups.")
                .foregroundStyle(.secondary)
            SecureField("sk-ant-…", text: $keyText)
                .textFieldStyle(.roundedBorder).font(.title3)
            HStack {
                Button("Cancel") { needKey = false }.glassButton()
                Spacer()
                Button("Save key and read", systemImage: "sparkles") {
                    needKey = false
                    if APIKeyStore.save(keyText), APIKeyStore.hasKey {
                        keyText = ""
                        askClaude()
                    } else {
                        saveError = "The iPad couldn't store that key. Try again, or add it in Grown-ups."
                    }
                }
                .glassButton(prominent: true, tint: .orange)
                .disabled(keyText.trimmingCharacters(in: .whitespaces).count < 20)
            }
        }
        .font(.title3)
        .padding(32)
        .presentationDetents([.medium])
    }

    // MARK: - Save

    /// A page with nothing but rests (or nothing read at all) isn't worth saving.
    private var hasNotes: Bool {
        score.hasNotes
    }

    private func save() {
        guard !saved, hasNotes else { return }
        var lesson = score.lesson(id: "my-photo-\(UUID().uuidString.prefix(8).lowercased())").lesson
        if score.title.trimmingCharacters(in: .whitespaces).isEmpty { lesson.title = "My piece" }
        do {
            try PieceStore.save(lesson)
            saved = true
            // Scanning is opened from My Pieces: go back to it rather than stacking a second copy.
            if !path.isEmpty { path.removeLast() }
            if path.last != .myPieces { path.append(.myPieces) }
        } catch {
            saveError = error.localizedDescription
        }
    }

    private static func keyName(_ n: Int) -> String {
        let majors = [-4: "A♭ major", -3: "E♭ major", -2: "B♭ major", -1: "F major", 0: "C major",
                      1: "G major", 2: "D major", 3: "A major", 4: "E major"]
        return majors[n] ?? "\(n)"
    }
}
