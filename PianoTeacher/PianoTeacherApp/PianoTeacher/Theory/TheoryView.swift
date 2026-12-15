import PianoLessons
import SwiftData
import SwiftUI

/// The theory workbook: the notebook side of piano lessons. A page of eight
/// questions at the kid's level, answered by tapping or by writing notes on
/// the staff. Wrong answers get a short note from the teacher in red pen.
struct TheoryView: View {
    @Binding var path: [Route]
    @Environment(PlayerState.self) private var player
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \LessonResult.playedAt, order: .reverse) private var results: [LessonResult]

    @State private var level: ExamLevel = .prepA
    @State private var pageNumber: Int?
    @State private var questions: [Theory.Question] = []
    @State private var index = 0
    @State private var right = 0
    @State private var firstTry = true
    @State private var picked: Int?
    @State private var written: [Int] = []
    @State private var wrongNow = false
    @State private var finished = false
    @State private var startedAt = Date()

    private var levelKey: String { "theoryLevel.\(player.currentID?.uuidString ?? "guest")" }
    private var homework: Int { Theory.homeworkPage(level, date: Date()) }

    private func best(_ page: Int) -> LessonResult? {
        results.filter { player.owns($0.profileID) && $0.lessonID == Theory.id(level, page: page) }.max { $0.stars < $1.stars }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            sidebar.frame(width: 320)
            if pageNumber != nil { notebook } else { cover }
        }
        .padding(24)
        .screenBackground(.brown)
        .navigationTitle("Theory Workbook")
        .onAppear {
            if let raw = UserDefaults.standard.string(forKey: levelKey), let l = ExamLevel(rawValue: raw) { level = l }
        }
        .onChange(of: level) { _, l in UserDefaults.standard.set(l.rawValue, forKey: levelKey); pageNumber = nil }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Theory").font(.display(34))
                Picker("Level", selection: $level) {
                    ForEach(ExamLevel.allCases) { Text($0.name).tag($0) }
                }
                .pickerStyle(.menu)
                .glassButton()
                Text((Theory.topics[level] ?? []).joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary)

                Button { open(homework) } label: {
                    HStack {
                        Image(systemName: "pencil.and.list.clipboard").font(.title2)
                        VStack(alignment: .leading) {
                            Text("This week's homework").font(.headline)
                            Text("Page \(homework)").font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let b = best(homework) { StarsView(count: b.stars, size: 16) } else { Text("To do").font(.caption.bold()).foregroundStyle(.orange) }
                    }
                    .padding(14).frame(maxWidth: .infinity)
                    .glassPanel(cornerRadius: 20, tint: Color.orange.opacity(0.25))
                }
                .buttonStyle(.plain)

                Button { open(homework + 1 + Int.random(in: 0..<200)) } label: {
                    Label("A fresh practice page", systemImage: "doc.badge.plus").font(.headline).frame(maxWidth: .infinity)
                }
                .glassButton(tint: .brown)

                let done = Set(results.filter { player.owns($0.profileID) && $0.mode == "theory" && $0.lessonID.hasPrefix("theory:\(level.rawValue):") }
                    .compactMap { Int($0.lessonID.split(separator: ":").last ?? "") }).sorted(by: >)
                if !done.isEmpty {
                    Text("Pages done").font(.headline).padding(.top, 6)
                    ForEach(done.prefix(12), id: \.self) { p in
                        Button { open(p) } label: {
                            HStack {
                                Text("Page \(p)")
                                Spacer()
                                StarsView(count: best(p)?.stars ?? 0, size: 14)
                            }
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .glassPanel(cornerRadius: 16)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    private var cover: some View {
        VStack(spacing: 18) {
            Pip(mood: .talking, size: 140)
            SpeechBubble(text: "Your theory notebook lives here. One page a week, eight questions, and I'll mark it in red pen. Ready?")
                .font(.title3)
            Button { open(homework) } label: {
                Label("Open this week's page", systemImage: "book.pages").font(.title2.bold())
            }
            .glassButton(prominent: true, tint: .orange)
            .controlSize(.extraLarge)
            .voiceButton("Open this week's page") { open(homework) }
            Button("Write notes with Apple Pencil", systemImage: "pencil.and.scribble") { path.append(.noteSketch) }
                .glassButton(tint: .purple)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Notebook page

    private var notebook: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("\(level.name) · Page \(pageNumber ?? 0)").font(.system(.title2, design: .serif).bold())
                Spacer()
                HStack(spacing: 6) {
                    ForEach(questions.indices, id: \.self) { i in
                        Circle().fill(i < index ? Color.green : i == index ? Color.orange : Color.gray.opacity(0.3)).frame(width: 12, height: 12)
                    }
                }
            }
            if finished { pageDone } else if questions.indices.contains(index) { question(questions[index]) }
            Spacer(minLength: 0)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(NotebookPaper())
        .clipShape(RoundedRectangle(cornerRadius: 24))
        .shadow(color: .black.opacity(0.12), radius: 12, y: 6)
    }

    private func question(_ q: Theory.Question) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("\(index + 1). \(q.prompt)").font(.system(size: 28, weight: .semibold, design: .serif))
            if let music = q.music {
                ScoreView(layout: ScoreLayout(lesson: music)).frame(height: 200).frame(maxWidth: 560)
            }
            if let sign = q.sign {
                Text(sign).font(.system(size: 96)).frame(maxWidth: .infinity)
            }
            switch q.answer {
            case .choice(let options, let correct):
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: min(4, options.count)), spacing: 12) {
                    ForEach(options.indices, id: \.self) { i in
                        Button { choose(i, q) } label: {
                            Text(options[i]).font(.title3.bold()).frame(maxWidth: .infinity, minHeight: 54)
                        }
                        .glassButton(prominent: picked == i, tint: picked == i ? (i == correct ? .green : .red) : nil)
                        .disabled(picked == correct)
                    }
                }
            case .write(let clef, _, _):
                NotebookStaff(clef: clef, notes: $written, maxNotes: q.kind == .writeTriad ? 3 : 1)
                    .frame(height: 220)
                HStack {
                    Text("Tap the staff to write. Tap a note again to rub it out.").font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                    Button("Check", systemImage: "checkmark") { checkWritten(q) }
                        .glassButton(prominent: true, tint: .green)
                        .disabled(written.isEmpty || isAnswered(q))
                        .voiceButton("Check", enabled: !written.isEmpty && !isAnswered(q)) { checkWritten(q) }
                }
            }
            if wrongNow {
                VStack(alignment: .leading, spacing: 10) {
                    Label(q.explanation, systemImage: "pencil")
                        .font(.system(size: 20, design: .serif)).foregroundStyle(.red)
                    Text(firstTry ? "" : "Have another go!").font(.headline).foregroundStyle(.secondary)
                }
                .transition(.opacity)
            }
            if isAnswered(q) {
                HStack {
                    Label(firstTry ? "Right first time!" : "Got it!", systemImage: "checkmark.seal.fill").font(.title3.bold()).foregroundStyle(.green)
                    Spacer()
                    Button(index + 1 < questions.count ? "Next" : "Finish page", systemImage: "arrow.right") { next() }
                        .glassButton(prominent: true, tint: player.tint)
                        .voiceButton(index + 1 < questions.count ? "Next" : "Finish page") { next() }
                }
            }
        }
        .animation(.snappy, value: wrongNow)
    }

    private var pageDone: some View {
        let stars = Theory.stars(right: right, of: questions.count)
        return VStack(spacing: 18) {
            Text("\(right) / \(questions.count)").font(.system(size: 80, weight: .heavy, design: .serif)).foregroundStyle(.red)
            StarsView(count: stars, size: 50, animated: true)
            Text(stars == 3 ? "Perfect page! Gold star from your teacher." : stars >= 2 ? "Great work. Check the red notes before your lesson." : "Good try. Read the red notes, then try a fresh page.")
                .font(.title3).multilineTextAlignment(.center)
            HStack {
                Button("Do it again", systemImage: "arrow.counterclockwise") { open(pageNumber ?? homework) }.glassButton()
                Button("Done", systemImage: "checkmark") { pageNumber = nil }.glassButton(prominent: true, tint: .green)
                    .voiceButton("Done") { pageNumber = nil }
            }
            .font(.title3.bold())
        }
        .frame(maxWidth: .infinity)
        .overlay { ConfettiBurst(trigger: stars == 3 ? 1 : 0).allowsHitTesting(false) }
    }

    // MARK: Actions

    private func open(_ page: Int) {
        pageNumber = page
        questions = Theory.page(level, number: page)
        index = 0; right = 0; firstTry = true; picked = nil; written = []; wrongNow = false; finished = false
        startedAt = Date()
    }

    private func isAnswered(_ q: Theory.Question) -> Bool {
        switch q.answer {
        case .choice(_, let correct): picked == correct
        case .write: !wrongNow && !written.isEmpty && Theory.check(q, written: written)
        }
    }

    private func choose(_ i: Int, _ q: Theory.Question) {
        picked = i
        if Theory.check(q, choice: i) {
            if firstTry { right += 1 }
            firstTry = false   // score each question once, however many times it's checked
            wrongNow = false
        } else {
            firstTry = false
            wrongNow = true
        }
    }

    private func checkWritten(_ q: Theory.Question) {
        if Theory.check(q, written: written) {
            if firstTry { right += 1 }
            firstTry = false   // score each question once, however many times it's checked
            wrongNow = false
        } else {
            firstTry = false
            wrongNow = true
        }
    }

    private func next() {
        if index + 1 < questions.count {
            index += 1; firstTry = true; picked = nil; written = []; wrongNow = false
        } else {
            finished = true
            let stars = Theory.stars(right: right, of: questions.count)
            let r = LessonResult(lessonID: Theory.id(level, page: pageNumber ?? 0), playedAt: Date(), stars: stars,
                                 accuracy: Double(right) / Double(max(1, questions.count)), wrongAttempts: questions.count - right,
                                 seconds: Date().timeIntervalSince(startedAt), profileID: player.currentID, mode: "theory", xp: 2 * right + 4)
            modelContext.insert(r)
            try? modelContext.save()
        }
    }
}

/// Lined notebook paper with a red margin.
struct NotebookPaper: View {
    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(red: 1, green: 0.995, blue: 0.96)))
            var y: CGFloat = 70
            while y < size.height {
                var line = Path()
                line.move(to: CGPoint(x: 0, y: y)); line.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(line, with: .color(.blue.opacity(0.12)), lineWidth: 1)
                y += 34
            }
            var margin = Path()
            margin.move(to: CGPoint(x: 14, y: 0)); margin.addLine(to: CGPoint(x: 14, y: size.height))
            context.stroke(margin, with: .color(.red.opacity(0.35)), lineWidth: 1.5)
        }
        .environment(\.colorScheme, .light)
    }
}

/// A staff to write on: tap a line or space to put a note there (white
/// keys), tap it again to rub it out.
struct NotebookStaff: View {
    let clef: Hand
    @Binding var notes: [Int]
    var maxNotes = 1

    /// White keys from two ledger lines below the staff to two above.
    private var bottomLine: Int { clef == .left ? 43 : 64 }    // G2 or E4
    private static let white = (21...108).filter { [0, 2, 4, 5, 7, 9, 11].contains($0 % 12) }

    private func step(of midi: Int) -> Int {
        (Self.white.firstIndex(of: midi) ?? 0) - (Self.white.firstIndex(of: bottomLine) ?? 0)
    }

    private func midi(ofStep s: Int) -> Int? {
        let i = (Self.white.firstIndex(of: bottomLine) ?? 0) + s
        return Self.white.indices.contains(i) ? Self.white[i] : nil
    }

    var body: some View {
        GeometryReader { geo in
            let space = min(geo.size.height / 12, 22)
            let bottomY = geo.size.height / 2 + space * 2
            let x0: CGFloat = 20, noteX = geo.size.width * 0.45
            Canvas { context, size in
                for k in 0..<5 {
                    var p = Path()
                    let y = bottomY - CGFloat(k) * space
                    p.move(to: CGPoint(x: x0, y: y)); p.addLine(to: CGPoint(x: size.width - 20, y: y))
                    context.stroke(p, with: .color(.black.opacity(0.75)), lineWidth: max(1, space * 0.09))
                }
                let clefGlyph: MusicFont.Glyph = clef == .left ? .fClef : .gClef
                if let g = MusicFont.path(clefGlyph, staffSpace: space) {
                    let lineY = bottomY - (clef == .left ? 3 : 1) * space
                    context.fill(g.path.offsetBy(dx: x0 + space * 0.6, dy: lineY), with: .color(.black))
                }
                for m in notes {
                    let s = step(of: m)
                    let y = bottomY - CGFloat(s) * space / 2
                    // Ledger lines for notes outside the staff.
                    var ledgers: [Int] = []
                    if s <= -2 { ledgers = Array(stride(from: -2, through: s, by: -2)) }
                    if s >= 10 { ledgers = Array(stride(from: 10, through: s, by: 2)) }
                    for l in ledgers {
                        var p = Path()
                        let ly = bottomY - CGFloat(l) * space / 2
                        p.move(to: CGPoint(x: noteX - space * 0.9, y: ly)); p.addLine(to: CGPoint(x: noteX + space * 1.2, y: ly))
                        context.stroke(p, with: .color(.black.opacity(0.75)), lineWidth: max(1, space * 0.12))
                    }
                    if let head = MusicFont.path(.noteheadWhole, staffSpace: space) {
                        context.fill(head.path.offsetBy(dx: noteX - space * 0.7, dy: y), with: .color(.indigo))
                    } else {
                        context.stroke(Path(ellipseIn: CGRect(x: noteX - space * 0.7, y: y - space * 0.45, width: space * 1.4, height: space * 0.9)),
                                       with: .color(.indigo), lineWidth: 3)
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { location in
                let s = Int(((bottomY - location.y) / (space / 2)).rounded())
                guard (-4...12).contains(s), let m = midi(ofStep: s) else { return }
                if let i = notes.firstIndex(of: m) {
                    notes.remove(at: i)
                } else if maxNotes == 1 {
                    notes = [m]
                } else if notes.count < maxNotes {
                    notes.append(m)
                }
            }
        }
        .padding(.vertical, 8)
        .background(.white.opacity(0.6), in: RoundedRectangle(cornerRadius: 18))
        .accessibilityLabel("Staff to write notes on")
    }
}
