import PencilKit
import PianoEar
import PianoLessons
import SwiftData
import SwiftUI

/// Note Sketch: write notes on the staff with the Apple Pencil. Each note is
/// read (whole, half, quarter or eighth, and which line or space), turned
/// into a neat note, and played. Slide notes with a finger to change them.
struct NoteSketchView: View {
    @Environment(EarSession.self) private var ear
    @Environment(PlayerState.self) private var player
    @Environment(\.modelContext) private var modelContext

    @State private var tune: [SketchNote] = []
    @State private var undo: [[SketchNote]] = []
    @State private var harmonyOn = false
    @State private var selected: UUID?
    @State private var playing: Int?
    @State private var playTask: Task<Void, Never>?
    @State private var line = "Write a note on the staff with your Apple Pencil. I'll play it!"
    @State private var mood: Pip.Mood = .talking
    @State private var showNames = true
    @State private var fingerDraws = false
    @State private var clearInk = 0
    @State private var saved = false
    @State private var title = ""

    /// Smoke tests start with a sample tune.
    static var sample = false

    /// One staff space, in points.
    static let space: CGFloat = 17
    /// Staff spaces above the treble's top line (room for high notes).
    static let top: CGFloat = 4
    static let height: CGFloat = (top + 10 + 5) * space

    private var harmony: [TuneSmith.Chord] { harmonyOn ? TuneSmith.harmony(tune) : [] }

    var body: some View {
        VStack(spacing: 16) {
            header
            GeometryReader { geo in
                let layout = SketchLayout(tune: tune, width: geo.size.width)
                ZStack(alignment: .topLeading) {
                    StaffCanvas(layout: layout, tune: tune, harmony: harmony, selected: selected,
                                playing: playing, showNames: showNames)
                    PencilPad(fingerDraws: fingerDraws, clear: clearInk,
                              onNote: { strokes in recognised(strokes, layout: layout) },
                              onTap: { p in tap(p, layout: layout) },
                              onDrag: { p, phase in drag(p, phase, layout: layout) })
                }
                .glassPanel(cornerRadius: 30)
            }
            .frame(height: Self.height + 30)
            controls
        }
        .padding(28)
        .screenBackground(player.tint)
        .navigationTitle("Note Sketch")
        .onAppear {
            ear.acquire()
            ear.expect([])
            if Self.sample && tune.isEmpty {
                // Smoke tests: a short tune with harmony, so the screen has something on it.
                let sample: [(Int, NoteSketch.Kind)] = [(64, .quarter), (62, .quarter), (60, .half), (67, .eighth), (65, .eighth),
                                                        (64, .quarter), (62, .half), (60, .whole)]
                tune = sample.map { SketchNote(step: SketchStaff.step(ofMidi: $0.0), kind: $0.1) }
                harmonyOn = true
                selected = tune[3].id
            }
        }
        .onDisappear { playTask?.cancel(); ear.cancelDemo(); ear.release() }
    }

    // MARK: Pieces of the screen

    private var header: some View {
        HStack(spacing: 18) {
            Pip(mood: mood, size: 90)
            SpeechBubble(text: line).font(.title3)
            Spacer()
            Button(showNames ? "Names on" : "Names off", systemImage: "textformat") { showNames.toggle() }
                .glassButton(prominent: showNames)
            Button(fingerDraws ? "Finger draws" : "Pencil draws", systemImage: fingerDraws ? "hand.point.up.left" : "applepencil") {
                fingerDraws.toggle()
            }
            .glassButton(prominent: fingerDraws)
        }
    }

    private var controls: some View {
        HStack(spacing: 14) {
            Button(playing == nil ? "Play" : "Stop", systemImage: playing == nil ? "play.fill" : "stop.fill") {
                playing == nil ? play() : stop()
            }
            .glassButton(prominent: true, tint: .green)
            .disabled(tune.isEmpty)
            .voiceButton("Play", enabled: !tune.isEmpty && playing == nil) { play() }
            Button("Fix my tune", systemImage: "wand.and.stars") { fix() }
                .glassButton(tint: .purple)
                .disabled(tune.isEmpty)
                .voiceButton("Fix my tune", enabled: !tune.isEmpty) { fix() }
            Button(harmonyOn ? "Harmony on" : "Add harmony", systemImage: "music.note.list") { toggleHarmony() }
                .glassButton(prominent: harmonyOn, tint: harmonyOn ? .orange : nil)
                .disabled(tune.isEmpty)
                .voiceButton("Add harmony", enabled: !tune.isEmpty && !harmonyOn) { toggleHarmony() }
            if let id = selected, let i = tune.firstIndex(where: { $0.id == id }) {
                Divider().frame(height: 30)
                Button("Shorter", systemImage: "minus") { change(i) { $0.kind = $0.kind.shorter ?? $0.kind } }
                    .glassButton().disabled(tune[i].kind.shorter == nil)
                Button("Longer", systemImage: "plus") { change(i) { $0.kind = $0.kind.longer ?? $0.kind } }
                    .glassButton().disabled(tune[i].kind.longer == nil)
                Button("Delete", systemImage: "trash", role: .destructive) { remember(); tune.remove(at: i); selected = nil }
                    .glassButton()
            }
            Spacer()
            Button("Undo", systemImage: "arrow.uturn.backward") { if let last = undo.popLast() { tune = last; selected = nil } }
                .glassButton().disabled(undo.isEmpty)
            Button("Clear", systemImage: "xmark") { remember(); tune = []; selected = nil; harmonyOn = false }
                .glassButton().disabled(tune.isEmpty)
            Button(saved ? "Saved" : "Save", systemImage: saved ? "checkmark" : "square.and.arrow.down") { save() }
                .glassButton(tint: .blue).disabled(tune.isEmpty || saved)
        }
        .font(.headline)
    }

    // MARK: Pencil and fingers

    private func recognised(_ strokes: [[CGPoint]], layout: SketchLayout) {
        clearInk += 1
        let pts = strokes.map { $0.map { layout.staffPoint($0) } }
        guard let reading = NoteSketch.recognise(pts) else {
            mood = .thinking
            line = "Hmm, I couldn't read that one. Draw a round notehead sitting on a line or in a space."
            return
        }
        let note = SketchNote(step: reading.step, kind: reading.kind)
        remember()
        let index = layout.insertionIndex(atX: reading.x * Self.space)
        tune.insert(note, at: index)
        selected = note.id
        saved = false
        mood = .cheering
        line = "\(reading.kind.name), \(Piano.name(note.midi)). \(beatsText(reading.kind))"
        sound([note.midi], beats: min(note.beats, 1.5))
    }

    private func beatsText(_ kind: NoteSketch.Kind) -> String {
        switch kind {
        case .whole: "Hold it for 4 beats."
        case .dottedHalf: "Hold it for 3 beats."
        case .half: "Hold it for 2 beats."
        case .quarter: "One beat."
        case .eighth: "Half a beat: quick!"
        }
    }

    private func tap(_ p: CGPoint, layout: SketchLayout) {
        if let i = layout.noteIndex(near: p, tune: tune) {
            selected = tune[i].id
            sound([tune[i].midi], beats: 0.6)
            line = "\(tune[i].kind.name), \(Piano.name(tune[i].midi)). Slide it up or down with your finger."
        } else {
            selected = nil
        }
    }

    @State private var dragging: (index: Int, startStep: Int, startY: CGFloat)?

    private func drag(_ p: CGPoint, _ phase: PencilPad.Phase, layout: SketchLayout) {
        switch phase {
        case .began:
            guard let i = layout.noteIndex(near: p, tune: tune) else { dragging = nil; return }
            remember()
            dragging = (i, tune[i].step, p.y)
            selected = tune[i].id
        case .changed:
            guard let d = dragging, tune.indices.contains(d.index) else { return }
            let steps = Int(((p.y - d.startY) / (Self.space / 2)).rounded())
            let step = min(SketchStaff.stepRange.upperBound, max(SketchStaff.stepRange.lowerBound, d.startStep + steps))
            if step != tune[d.index].step {
                tune[d.index].step = step
                saved = false
                sound([tune[d.index].midi], beats: 0.4)
                line = "\(Piano.name(tune[d.index].midi))"
            }
        case .ended:
            dragging = nil
        }
    }

    // MARK: Actions

    private func remember() {
        undo.append(tune)
        if undo.count > 50 { undo.removeFirst() }
    }

    private func change(_ i: Int, _ edit: (inout SketchNote) -> Void) {
        remember()
        edit(&tune[i])
        saved = false
        sound([tune[i].midi], beats: tune[i].beats)
        line = "\(tune[i].kind.name). \(beatsText(tune[i].kind))"
    }

    private func sound(_ midis: [Int], beats: Double) {
        let notes = midis.map { DemoNote(midi: $0, start: 0, duration: 0.6 * max(0.4, beats), step: 0) }
        Task { await ear.demo(notes, then: []) }
    }

    private func play() {
        stop()
        let demo = TuneSmith.demo(tune, harmony: harmony)
        mood = .listening
        line = harmonyOn ? "Here's your tune, with harmony in the left hand." : "Here's your tune so far!"
        let times = demo.filter { $0.step >= 0 }.map { ($0.step, $0.start) }
        playTask = Task {
            let sound = Task { await ear.demo(demo, then: []) }
            let started = Date()
            for (i, t) in times {
                let wait = t - Date().timeIntervalSince(started)
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                if Task.isCancelled { break }
                playing = i
            }
            await sound.value
            if !Task.isCancelled { playing = nil; mood = .cheering; line = "What a tune! Try Fix my tune or Add harmony." }
        }
    }

    private func stop() {
        playTask?.cancel()
        playTask = nil
        ear.cancelDemo()
        playing = nil
    }

    private func fix() {
        remember()
        let (fixed, changes) = TuneSmith.fix(tune)
        tune = fixed
        saved = false
        mood = .cheering
        line = changes.joined(separator: " ")
        play()
    }

    private func toggleHarmony() {
        harmonyOn.toggle()
        saved = false
        if harmonyOn {
            let names = TuneSmith.harmony(tune).map(\.name).joined(separator: " → ")
            line = "I added chords under your tune: \(names). Listen!"
            play()
        } else {
            line = "Harmony off. Just your tune now."
        }
    }

    private func save() {
        let name = player.name.map { "\($0)'s Pencil Tune" } ?? "My Pencil Tune"
        let id = Composer.prefix + UUID().uuidString.prefix(8).lowercased()
        let lesson = TuneSmith.lesson(tune, harmony: harmony, id: id, title: name)
        do { try PieceStore.save(lesson) } catch { return }
        modelContext.insert(LessonResult(lessonID: lesson.id, playedAt: Date(), stars: 1, accuracy: 1, wrongAttempts: 0,
                                         seconds: 0, profileID: player.currentID, mode: "compose", xp: 15))
        try? modelContext.save()
        saved = true
        line = "Saved to My Pieces as “\(name)”. Now you can learn to play it!"
    }
}

// MARK: - Layout

/// Where the staff and each note sit on screen.
struct SketchLayout {
    let tune: [SketchNote]
    let width: CGFloat
    var sp: CGFloat { NoteSketchView.space }
    var left: CGFloat { sp * 7 }                       // clefs and 4/4
    var staffTop: CGFloat { NoteSketchView.top * sp }

    /// Room for one more note at the end, where the next one is drawn.
    var gap: CGFloat {
        let bars = CGFloat(barLines.count)
        return min(sp * 3.6, max(sp * 1.6, (width - left - sp * 6 - bars * sp) / CGFloat(max(tune.count + 1, 8))))
    }

    /// Beat at which each bar line falls (after which notes).
    var barLines: [Int] {
        var out: [Int] = []
        var beat = 0.0
        for (i, n) in tune.enumerated() {
            beat += n.beats
            if beat.truncatingRemainder(dividingBy: TuneSmith.beatsPerBar) < 1e-9, i < tune.count - 1 { out.append(i) }
        }
        return out
    }

    func x(of index: Int) -> CGFloat {
        let barsBefore = CGFloat(barLines.filter { $0 < index }.count)
        return left + sp * 1.5 + CGFloat(index) * gap + barsBefore * sp
    }

    func y(ofStep step: Int) -> CGFloat { staffTop + CGFloat(step) * sp / 2 }

    /// Screen point to staff spaces (y = 0 on the treble's top line).
    func staffPoint(_ p: CGPoint) -> NoteSketch.Point {
        NoteSketch.Point(x: Double(p.x / sp), y: Double((p.y - staffTop) / sp))
    }

    /// Where a note drawn at `x` goes in the tune.
    func insertionIndex(atX x: Double) -> Int {
        tune.indices.first { CGFloat(x) < self.x(of: $0) } ?? tune.count
    }

    func noteIndex(near p: CGPoint, tune: [SketchNote]) -> Int? {
        let hits = tune.indices.filter { abs(x(of: $0) - p.x) < max(gap / 2, sp) }
        return hits.min { abs(y(ofStep: tune[$0].step) - p.y) < abs(y(ofStep: tune[$1].step) - p.y) }
            .flatMap { abs(y(ofStep: tune[$0].step) - p.y) < sp * 4 ? $0 : nil }
    }
}

// MARK: - Drawing

private struct StaffCanvas: View {
    let layout: SketchLayout
    let tune: [SketchNote]
    let harmony: [TuneSmith.Chord]
    let selected: UUID?
    let playing: Int?
    let showNames: Bool

    var body: some View {
        Canvas { ctx, size in
            let sp = layout.sp
            let ink = GraphicsContext.Shading.color(.primary)
            // Staff lines: treble steps 0...8, bass steps 12...20.
            for step in [0, 2, 4, 6, 8, 12, 14, 16, 18, 20] {
                var p = Path()
                p.move(to: CGPoint(x: sp, y: layout.y(ofStep: step)))
                p.addLine(to: CGPoint(x: size.width - sp, y: layout.y(ofStep: step)))
                ctx.stroke(p, with: ink, lineWidth: 1.2)
            }
            // Brace line, clefs and time signature.
            var brace = Path()
            brace.move(to: CGPoint(x: sp, y: layout.y(ofStep: 0)))
            brace.addLine(to: CGPoint(x: sp, y: layout.y(ofStep: 20)))
            ctx.stroke(brace, with: ink, lineWidth: 2)
            glyph(ctx, .gClef, at: CGPoint(x: sp * 1.6, y: layout.y(ofStep: 6)))
            glyph(ctx, .fClef, at: CGPoint(x: sp * 1.6, y: layout.y(ofStep: 14)))
            for step in [2, 6, 14, 18] {
                glyph(ctx, MusicFont.Glyph.timeSigDigit(4), at: CGPoint(x: sp * 4.6, y: layout.y(ofStep: step)))
            }
            // Bar lines.
            for i in layout.barLines {
                let x = (layout.x(of: i) + layout.x(of: i + 1)) / 2
                var p = Path()
                p.move(to: CGPoint(x: x, y: layout.y(ofStep: 0)))
                p.addLine(to: CGPoint(x: x, y: layout.y(ofStep: 20)))
                ctx.stroke(p, with: ink, lineWidth: 1.2)
            }
            // Harmony: chord noteheads in the bass at the start of each bar.
            var beat = 0.0
            var startOf: [Double: Int] = [:]
            for (i, n) in tune.enumerated() { startOf[beat] = startOf[beat] ?? i; beat += n.beats }
            for c in harmony {
                guard let i = startOf[c.beat] ?? tune.indices.last else { continue }
                let x = layout.x(of: i)
                for m in c.notes {
                    let step = SketchStaff.step(ofMidi: m)
                    glyph(ctx, .noteheadWhole, at: CGPoint(x: x - sp * 0.7, y: layout.y(ofStep: step)), colour: .orange)
                }
                ctx.draw(Text(c.name).font(.system(size: sp * 0.9, weight: .bold)).foregroundStyle(.orange),
                         at: CGPoint(x: x, y: layout.y(ofStep: 22) + sp * 0.6))
            }
            // The tune.
            for (i, n) in tune.enumerated() {
                let x = layout.x(of: i), y = layout.y(ofStep: n.step)
                let colour: Color = playing == i ? .green : (n.id == selected ? .blue : .primary)
                for l in SketchStaff.ledgerSteps(for: n.step) {
                    var p = Path()
                    p.move(to: CGPoint(x: x - sp * 1.0, y: layout.y(ofStep: l)))
                    p.addLine(to: CGPoint(x: x + sp * 1.0, y: layout.y(ofStep: l)))
                    ctx.stroke(p, with: ink, lineWidth: 1.2)
                }
                let head: MusicFont.Glyph = switch n.kind {
                case .whole: .noteheadWhole
                case .dottedHalf, .half: .noteheadHalf
                case .quarter, .eighth: .noteheadBlack
                }
                let headWidth = sp * 1.18
                glyph(ctx, head, at: CGPoint(x: x - headWidth / 2, y: y), colour: colour)
                if n.kind == .dottedHalf {
                    glyph(ctx, .augmentationDot, at: CGPoint(x: x + headWidth * 0.75, y: n.step % 2 == 0 ? y - sp / 2 : y), colour: colour)
                }
                if n.kind != .whole {
                    let up = SketchStaff.stemUp(n.step)
                    let stemX = up ? x + headWidth / 2 - 0.6 : x - headWidth / 2 + 0.6
                    let tip = up ? y - sp * 3.5 : y + sp * 3.5
                    var stem = Path()
                    stem.move(to: CGPoint(x: stemX, y: y))
                    stem.addLine(to: CGPoint(x: stemX, y: tip))
                    ctx.stroke(stem, with: .color(colour), lineWidth: 1.4)
                    if n.kind == .eighth {
                        glyph(ctx, up ? .flag8thUp : .flag8thDown, at: CGPoint(x: stemX - 0.7, y: tip), colour: colour)
                    }
                }
                if showNames {
                    ctx.draw(Text(Piano.name(n.midi)).font(.system(size: sp * 0.8, weight: .semibold)).foregroundStyle(colour.opacity(0.8)),
                             at: CGPoint(x: x, y: layout.y(ofStep: -6) - sp * 0.2))
                }
            }
            // Where the next note goes.
            let nextX = layout.x(of: tune.count)
            var ghost = Path()
            ghost.addRoundedRect(in: CGRect(x: nextX - sp * 1.1, y: layout.y(ofStep: -3), width: sp * 2.2, height: layout.y(ofStep: 23) - layout.y(ofStep: -3)),
                                 cornerSize: CGSize(width: sp, height: sp))
            ctx.fill(ghost, with: .color(.accentColor.opacity(0.07)))
        }
    }

    private func glyph(_ ctx: GraphicsContext, _ g: MusicFont.Glyph, at p: CGPoint, colour: Color = .primary) {
        guard let (path, _) = MusicFont.path(g, staffSpace: layout.sp) else { return }
        ctx.fill(path.applying(CGAffineTransform(translationX: p.x, y: p.y)), with: .color(colour))
    }
}

// MARK: - PencilKit

/// A transparent PencilKit canvas: the Pencil writes, a finger taps and drags.
struct PencilPad: UIViewRepresentable {
    enum Phase { case began, changed, ended }
    let fingerDraws: Bool
    /// Bump to wipe the ink.
    let clear: Int
    let onNote: ([[CGPoint]]) -> Void
    let onTap: (CGPoint) -> Void
    let onDrag: (CGPoint, Phase) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> PKCanvasView {
        let canvas = PKCanvasView()
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.isScrollEnabled = false
        canvas.tool = PKInkingTool(.pen, color: .systemBlue, width: 5)
        canvas.delegate = context.coordinator
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        tap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.panned(_:)))
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        canvas.addGestureRecognizer(tap)
        canvas.addGestureRecognizer(pan)
        context.coordinator.fingerGestures = [tap, pan]
        update(canvas, context: context)
        return canvas
    }

    func updateUIView(_ canvas: PKCanvasView, context: Context) {
        context.coordinator.parent = self
        update(canvas, context: context)
    }

    private func update(_ canvas: PKCanvasView, context: Context) {
        canvas.drawingPolicy = fingerDraws ? .anyInput : .pencilOnly
        context.coordinator.fingerGestures.forEach { $0.isEnabled = !fingerDraws }
        if context.coordinator.cleared != clear {
            context.coordinator.cleared = clear
            context.coordinator.ignoring = true
            canvas.drawing = PKDrawing()
            context.coordinator.ignoring = false
        }
    }

    @MainActor
    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var parent: PencilPad
        var fingerGestures: [UIGestureRecognizer] = []
        var cleared = 0
        var ignoring = false
        private var pending: Task<Void, Never>?

        init(_ parent: PencilPad) { self.parent = parent; cleared = parent.clear }

        func canvasViewDrawingDidChange(_ canvas: PKCanvasView) {
            guard !ignoring, !canvas.drawing.strokes.isEmpty else { return }
            // Wait for a short pause: a note can take several strokes.
            pending?.cancel()
            pending = Task { [weak self, weak canvas] in
                try? await Task.sleep(for: .milliseconds(650))
                guard !Task.isCancelled, let self, let canvas else { return }
                let strokes = canvas.drawing.strokes.map { stroke in
                    stroke.path.interpolatedPoints(by: .distance(2)).map { $0.location.applying(stroke.transform) }
                }
                self.parent.onNote(strokes)
            }
        }

        @objc func tapped(_ g: UITapGestureRecognizer) {
            parent.onTap(g.location(in: g.view))
        }

        @objc func panned(_ g: UIPanGestureRecognizer) {
            let p = g.location(in: g.view)
            switch g.state {
            case .began: parent.onDrag(p, .began)
            case .changed: parent.onDrag(p, .changed)
            default: parent.onDrag(p, .ended)
            }
        }
    }
}
