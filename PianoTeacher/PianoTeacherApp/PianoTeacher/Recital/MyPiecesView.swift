import PianoLessons
import SwiftUI
import UniformTypeIdentifiers

/// My Pieces: music from a real teacher, imported as MusicXML. A scanning
/// app turns a photo of the sheet music into MusicXML; this screen reads it
/// and turns it into a lesson (and a recital piece).
struct MyPiecesView: View {
    @Binding var path: [Route]
    @Environment(PlayerState.self) private var player
    @State private var pieces: [Lesson] = []
    @State private var importing = false
    @State private var preview: MusicXMLImport.Result?
    @State private var previewTitle = ""
    @State private var error: String?
    @State private var showHow = false
    /// A recital plan for a different piece, waiting for "switch?".
    @State private var switchTo: RecitalPlan?

    private static let types: [UTType] = [
        UTType(filenameExtension: "musicxml"), UTType(filenameExtension: "mxl"),
        UTType("com.recordare.musicxml"), UTType("com.recordare.musicxml.compressed"), .xml,
    ].compactMap { $0 }

    var body: some View {
        content
            .confirmationDialog("You're already getting another piece ready for a recital.",
                                isPresented: Binding(get: { switchTo != nil }, set: { if !$0 { switchTo = nil } }),
                                titleVisibility: .visible) {
                Button("Switch my recital to \(switchTo.flatMap { LessonLibrary.lesson($0.pieceID)?.title } ?? "this piece")") {
                    if let plan = switchTo { RecitalStore.save(plan, for: player.currentID) }
                    switchTo = nil
                    path.append(.recital)
                }
                Button("Keep my current piece") {
                    switchTo = nil
                    path.append(.recital)
                }
            }
    }

    private var content: some View {
        HStack(alignment: .top, spacing: 28) {
            VStack(spacing: 18) {
                Pip(mood: .talking, size: 130)
                SpeechBubble(text: "Got music from your teacher? Take a photo of it and I'll turn it into lessons, and help you get it ready to perform.")
                    .font(.title3)
                Button { path.append(.scanMusic) } label: {
                    Label("Scan sheet music", systemImage: "camera.viewfinder").font(.title2.bold()).frame(maxWidth: .infinity)
                }
                .glassButton(prominent: true, tint: player.tint)
                .controlSize(.extraLarge)
                .voiceButton("Scan sheet music") { path.append(.scanMusic) }
                Button { importing = true } label: {
                    Label("Import a MusicXML file", systemImage: "doc.badge.plus").font(.title3.bold()).frame(maxWidth: .infinity)
                }
                .glassButton(tint: player.tint)
                Button { path.append(.melodyMaker) } label: {
                    Label("Make up my own song", systemImage: "music.quarternote.3").font(.title3.bold()).frame(maxWidth: .infinity)
                }
                .glassButton(tint: .purple)
                .voiceButton("Make up my own song") { path.append(.melodyMaker) }
                howCard
                Spacer(minLength: 0)
            }
            .frame(width: 400)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("My Pieces").font(.display(34))
                    if pieces.isEmpty {
                        Text("No pieces yet. Scan one to get started.")
                            .font(.title3).foregroundStyle(.secondary)
                            .padding(30).frame(maxWidth: .infinity).glassPanel(cornerRadius: 28)
                    }
                    ForEach(pieces) { piece in
                        pieceRow(piece)
                    }
                }
                .padding(.bottom, 40)
            }
            .scrollIndicators(.hidden)
        }
        .padding(28)
        .screenBackground(player.tint)
        .navigationTitle("My Pieces")
        .onAppear { pieces = MyPieces.shared.all }
        .fileImporter(isPresented: $importing, allowedContentTypes: Self.types) { result in
            switch result {
            case .success(let url):
                do {
                    let r = try PieceStore.read(url)
                    preview = r
                    previewTitle = r.lesson.title
                } catch {
                    self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                }
            case .failure(let e):
                error = e.localizedDescription
            }
        }
        .alert("Couldn't import that", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: {
            Text(error ?? "")
        }
        .sheet(item: Binding(get: { preview.map(PreviewItem.init) }, set: { if $0 == nil { preview = nil } })) { item in
            ImportPreview(result: item.result, title: $previewTitle) {
                var lesson = item.result.lesson
                lesson.title = previewTitle.isEmpty ? lesson.title : previewTitle
                do {
                    try PieceStore.save(lesson)
                    pieces = MyPieces.shared.all
                } catch {
                    self.error = error.localizedDescription
                }
                preview = nil
            } cancel: {
                preview = nil
            }
            .presentationSizing(.page)
        }
    }

    private var howCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.snappy) { showHow.toggle() }
            } label: {
                Label("How do I get my sheet music in?", systemImage: showHow ? "chevron.down" : "chevron.right")
                    .font(.headline)
            }
            .buttonStyle(.plain)
            if showHow {
                VStack(alignment: .leading, spacing: 8) {
                    step(1, "Tap Scan sheet music and photograph each page, flat and in good light. Got a PDF? Choose “Open a PDF” there instead.")
                    step(2, "Check what I read next to the photo. Tap any wrong note to fix it.")
                    step(3, "Page too hard? Tap Ask Claude to read it (needs internet and a grown-up's key).")
                    step(4, "Or import a MusicXML file from a scanning or notation app.")
                    Text("Notation apps like MuseScore can export MusicXML too. Your pieces stay on this iPad.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .transition(.opacity)
            }
        }
        .padding(18)
        .glassPanel(cornerRadius: 24)
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(n)").font(.headline).frame(width: 26, height: 26).background(Circle().fill(player.tint.opacity(0.25)))
            Text(text).font(.subheadline)
        }
    }

    private func pieceRow(_ piece: Lesson) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "music.note.list").font(.title).foregroundStyle(player.tint).frame(width: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(piece.title).font(.title3.bold())
                Text("\(piece.barCount) bars · \(piece.timeSignature[0])/\(piece.timeSignature[1]) · \(piece.hands == .both ? "both hands" : "\(piece.hands.rawValue) hand")")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Learn", systemImage: "book.fill") { path.append(.learn(piece.id)) }.glassButton()
            Button("Play", systemImage: "metronome.fill") { path.append(.play(piece.id, 75)) }.glassButton()
            Button("Recital prep", systemImage: "star.fill") {
                let plan = RecitalPlan(pieceID: piece.id, event: "Recital",
                                       date: Calendar.current.date(byAdding: .day, value: 21, to: Date())!, started: Date())
                if let existing = RecitalStore.load(player.currentID), existing.pieceID != piece.id {
                    switchTo = plan        // ask before replacing another piece's plan
                } else {
                    if RecitalStore.load(player.currentID) == nil { RecitalStore.save(plan, for: player.currentID) }
                    path.append(.recital)
                }
            }
            .glassButton(prominent: true, tint: player.tint)
            Menu {
                Button("Delete", systemImage: "trash", role: .destructive) {
                    PieceStore.delete(piece.id)
                    pieces = MyPieces.shared.all
                }
            } label: {
                Image(systemName: "ellipsis.circle").font(.title2)
            }
        }
        .font(.headline)
        .padding(18)
        .glassPanel(cornerRadius: 24)
    }
}

private struct PreviewItem: Identifiable {
    let result: MusicXMLImport.Result
    var id: String { result.lesson.id }
}

/// What the import made of the file, before saving it.
private struct ImportPreview: View {
    let result: MusicXMLImport.Result
    @Binding var title: String
    let save: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                TextField("Title", text: $title).font(.display(32))
                Spacer()
                Button("Cancel", action: cancel).glassButton()
                Button("Save piece", systemImage: "checkmark", action: save)
                    .glassButton(prominent: true, tint: .green)
                    .voiceButton("Save piece", action: save)
            }
            .font(.headline)
            let l = result.lesson
            Text("\(l.barCount) bars · \(l.timeSignature[0])/\(l.timeSignature[1]) · \(Int(l.tempo)) beats a minute · \(l.hands == .both ? "both hands" : "\(l.hands.rawValue) hand")")
                .font(.headline).foregroundStyle(.secondary)
            ScoreView(layout: ScoreLayout(lesson: l), focusEvent: 0)
                .scorePaper()
                .frame(height: 300)
            if !result.notes.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("I simplified a few things so I can listen for them:").font(.headline)
                    ForEach(result.notes, id: \.self) { note in
                        Label(note, systemImage: "wand.and.stars").font(.subheadline)
                    }
                }
                .padding(16)
                .glassPanel(cornerRadius: 20)
            }
            Text("Check it against the printed music. If a note looks wrong, fix it in the scanning app and import again.")
                .font(.footnote).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(32)
    }
}
