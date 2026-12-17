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
    /// Scribble marks (tap, tick, circle…) instead of drawing real notes.
    @AppStorage("sketchQuickMarks") private var quickMarks = true
    @State private var clearInk = 0
    @State private var saved = false
    @State private var title = ""
    /// Edit mode: notes jiggle, each with a ✕, tap one to swap its type.
    @State private var jiggle = false
    /// The My Pieces id once saved: later saves update the same piece.
    @State private var savedID: String?
    /// The jiggling note whose type menu is open.
    @State private var picker: UUID?
    /// A palette note being dragged onto the staff.
    @State private var ghost: Ghost?
    @State private var staffFrame: CGRect = .zero
    @State private var dragging: (index: Int, startStep: Int, startY: CGFloat, lastX: CGFloat)?

    struct Ghost: Equatable {
        var kind: NoteSketch.Kind
        /// Finger position in the sketch's coordinate space.
        var point: CGPoint
        /// The snapped line or space, when over the staff.
        var step: Int?
    }

    private var layout: SketchLayout { SketchLayout(tune: tune, width: staffFrame.width) }

    /// Smoke tests start with a sample tune.
    static var sample = false
    /// Smoke tests: open in edit mode with a type menu showing.
    static var sampleEdit = false

    /// One staff space, in points.
    static let space: CGFloat = 19
    /// Staff spaces above the treble's top line (room for high notes).
    static let top: CGFloat = 4
    static let height: CGFloat = (top + 10 + 5) * space

    private var harmony: [TuneSmith.Chord] { harmonyOn ? TuneSmith.harmony(tune) : [] }

    var body: some View {
        VStack(spacing: 14) {
            header
            palette
            GeometryReader { geo in
                let layout = SketchLayout(tune: tune, width: geo.size.width)
                ZStack(alignment: .topLeading) {
                    StaffCanvas(layout: layout, tune: tune, harmony: harmony, selected: selected,
                                playing: playing, showNames: showNames, jiggle: jiggle,
                                ghost: ghost.flatMap { g in g.step.map { (g.kind, localX(g.point), $0) } })
                    PencilPad(fingerDraws: fingerDraws, clear: clearInk,
                              onNote: { strokes in recognised(strokes, layout: layout) },
                              onTap: { p in tap(p, layout: layout) },
                              onDrag: { p, phase in drag(p, phase, layout: layout) },
                              onLongPress: { p in longPress(p, layout: layout) },
                              pause: quickMarks ? 0.9 : 1.2)
                    if let id = picker, let i = tune.firstIndex(where: { $0.id == id }) {
                        typeMenu(i, layout: layout)
                    }
                    if jiggle {
                        Button("Done", systemImage: "checkmark") { endJiggle() }
                            .font(.headline)
                            .glassButton(prominent: true, tint: .blue)
                            .voiceButton("Done") { endJiggle() }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                .glassPanel(cornerRadius: 30)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("sketch")) } action: { staffFrame = $0 }
            }
            .frame(height: Self.height + 30)
            controls
        }
        .coordinateSpace(.named("sketch"))
        .overlay(alignment: .topLeading) {
            // A palette note following the finger, until it's over the staff.
            if let g = ghost, g.step == nil {
                NoteTile(kind: g.kind, size: 54)
                    .opacity(0.85)
                    .position(g.point)
                    .allowsHitTesting(false)
            }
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
                if Self.sampleEdit { jiggle = true; selected = nil; picker = tune[2].id }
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
            Button(quickMarks ? "Scribble marks" : "Real notes", systemImage: quickMarks ? "scribble" : "music.note") {
                quickMarks.toggle()
                mood = .talking
                line = quickMarks
                    ? "Scribble marks: tap a dot for a quarter, tick for an eighth, circle for a half, circle and dot for a dotted half, round twice for a whole."
                    : "Real notes: draw the notehead on its line or space, then the stem and any flag."
            }
            .glassButton(prominent: quickMarks)
            Button(showNames ? "Names on" : "Names off", systemImage: "textformat") { showNames.toggle() }
                .glassButton(prominent: showNames)
            Button(fingerDraws ? "Finger draws" : "Pencil draws", systemImage: fingerDraws ? "hand.point.up.left" : "applepencil") {
                fingerDraws.toggle()
            }
            .glassButton(prominent: fingerDraws)
        }
    }

    /// Notes to drag onto the staff: for fingers, or when there's no Pencil.
    private var palette: some View {
        HStack(spacing: 12) {
            if quickMarks {
                markGuide
            } else {
                Text("Drag a note onto the staff, or tap to add it at the end")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            }
            Spacer()
            ForEach(NoteSketch.Kind.allCases, id: \.self) { kind in
                NoteTile(kind: kind, size: 46)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .glassPanel(cornerRadius: 16, interactive: true)
                    .accessibilityLabel(kind.name)
                    .accessibilityAddTraits(.isButton)
                    .gesture(paletteGesture(kind))
            }
        }
    }

    /// The scribble alphabet, always in view while it's on.
    private var markGuide: some View {
        HStack(spacing: 4) {
            ForEach(QuickMarks.guide, id: \.kind) { item in
                HStack(spacing: 2) {
                    MarkIcon(kind: item.kind).frame(width: 30, height: 30)
                    Image(systemName: "arrow.right").font(.caption2.bold()).foregroundStyle(.secondary)
                    NoteTile(kind: item.kind, size: 34)
                }
                .padding(.horizontal, 6).padding(.vertical, 2)
                .glassPanel(cornerRadius: 12)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(item.how): \(item.kind.name)")
                .onTapGesture { mood = .talking; line = "\(item.how) for a \(item.kind.name.lowercased())." }
            }
        }
    }

    private func paletteGesture(_ kind: NoteSketch.Kind) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("sketch"))
            .onChanged { v in
                let moved = hypot(v.translation.width, v.translation.height) > 6
                guard moved else { return }
                let step = snappedStep(v.location)
                if step != ghost?.step, let step {
                    sound([SketchStaff.midi(ofStep: step)], beats: 0.35)
                    line = "\(kind.name), \(Piano.name(SketchStaff.midi(ofStep: step)))"
                }
                ghost = Ghost(kind: kind, point: v.location, step: step)
            }
            .onEnded { v in
                let moved = hypot(v.translation.width, v.translation.height) > 6
                defer { ghost = nil }
                if !moved {
                    // A tap: add it at the end, at the last note's pitch.
                    add(SketchNote(step: tune.last?.step ?? 6, kind: kind), at: tune.count)
                } else if let step = snappedStep(v.location) {
                    add(SketchNote(step: step, kind: kind), at: layout.insertionIndex(atX: Double(localX(v.location))))
                }
            }
    }

    /// A point in the sketch space, relative to the staff panel.
    private func localX(_ p: CGPoint) -> CGFloat { p.x - staffFrame.minX }

    /// The staff line or space under a point in the sketch space, if any.
    private func snappedStep(_ p: CGPoint) -> Int? {
        guard staffFrame.insetBy(dx: 0, dy: -10).contains(p) else { return nil }
        let y = (p.y - staffFrame.minY - layout.staffTop) / Self.space
        return SketchStaff.step(atY: Double(y))
    }

    private func add(_ note: SketchNote, at index: Int) {
        guard !layout.isFull else { return staffFull() }
        remember()
        tune.insert(note, at: min(index, tune.count))
        selected = note.id
        saved = false
        mood = .cheering
        line = "\(note.kind.name), \(Piano.name(note.midi)). \(beatsText(note.kind))"
        sound([note.midi], beats: min(note.beats, 1.5))
    }

    /// Swap a jiggling note for another kind of note.
    private func typeMenu(_ i: Int, layout: SketchLayout) -> some View {
        let up = SketchStaff.stemUp(tune[i].step)
        let y = layout.y(ofStep: tune[i].step) + (up ? Self.space * 2.4 : -Self.space * 4.6)
        return HStack(spacing: 6) {
            ForEach(NoteSketch.Kind.allCases, id: \.self) { kind in
                Button {
                    change(i) { $0.kind = kind }
                    picker = nil
                } label: {
                    NoteTile(kind: kind, size: 40, highlighted: kind == tune[i].kind)
                        .padding(4)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(kind.name)
            }
        }
        .padding(8)
        .glassPanel(cornerRadius: 20)
        .fixedSize()
        .position(x: min(max(layout.x(of: i), 170), layout.width - 170), y: y)
        .transition(.scale.combined(with: .opacity))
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
                Button("Delete", systemImage: "trash", role: .destructive) { remember(); tune.remove(at: i); selected = nil; saved = false }
                    .glassButton()
            }
            Spacer()
            Button("Undo", systemImage: "arrow.uturn.backward") {
                if let last = undo.popLast() { tune = last; selected = nil; picker = nil; saved = false }
            }
                .glassButton().disabled(undo.isEmpty)
            Button("Clear", systemImage: "xmark") { remember(); tune = []; selected = nil; picker = nil; harmonyOn = false; saved = false }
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
        let reading: (x: Double, step: Int, kind: NoteSketch.Kind)
        if quickMarks {
            guard let m = QuickMarks.read(pts) else {
                mood = .thinking
                line = "Hmm, I couldn't read that mark. Tap a dot, draw a tick, a circle, a circle and a dot, or go round twice."
                return
            }
            reading = (m.x, m.step, m.kind)
        } else {
            guard let r = NoteSketch.recognise(pts) else {
                mood = .thinking
                line = "Hmm, I couldn't read that one. Draw a round notehead sitting on a line or in a space. Or switch on Scribble marks!"
                return
            }
            reading = (r.x, r.step, r.kind)
        }
        guard !layout.isFull else { return staffFull() }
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

    private func longPress(_ p: CGPoint, layout: SketchLayout) {
        guard !tune.isEmpty else { return }
        withAnimation(.spring) { jiggle = true; picker = nil }
        selected = nil
        mood = .talking
        line = "Edit mode! Tap ✕ to remove a note, tap a note to change its type, or drag it somewhere new."
    }

    private func endJiggle() {
        withAnimation(.spring) { jiggle = false; picker = nil }
        line = "Done editing. Press Play to hear it!"
    }

    private func tap(_ p: CGPoint, layout: SketchLayout) {
        if jiggle {
            if let i = tune.indices.first(where: { hypot(layout.badge(of: $0, tune: tune).x - p.x,
                                                         layout.badge(of: $0, tune: tune).y - p.y) < Self.space * 1.1 }) {
                remember()
                let gone = tune.remove(at: i)
                if picker == gone.id { picker = nil }
                saved = false
                if tune.isEmpty { endJiggle() }
            } else if let i = layout.noteIndex(near: p, tune: tune) {
                withAnimation(.spring(duration: 0.25)) { picker = picker == tune[i].id ? nil : tune[i].id }
                sound([tune[i].midi], beats: 0.5)
            } else if picker != nil {
                withAnimation { picker = nil }
            } else {
                endJiggle()
            }
            return
        }
        if let i = layout.noteIndex(near: p, tune: tune) {
            selected = tune[i].id
            sound([tune[i].midi], beats: 0.6)
            line = "\(tune[i].kind.name), \(Piano.name(tune[i].midi)). Slide it up or down with your finger."
        } else {
            selected = nil
        }
    }

    private func drag(_ p: CGPoint, _ phase: PencilPad.Phase, layout: SketchLayout) {
        switch phase {
        case .began:
            guard let i = layout.noteIndex(near: p, tune: tune) else { dragging = nil; return }
            remember()
            dragging = (i, tune[i].step, p.y, p.x)
            selected = tune[i].id
            picker = nil
        case .changed:
            guard var d = dragging, tune.indices.contains(d.index) else { return }
            // In edit mode, sliding sideways moves the note through the tune.
            if jiggle {
                let dx = p.x - d.lastX
                if dx > layout.gap * 0.6, d.index < tune.count - 1 {
                    tune.swapAt(d.index, d.index + 1); d.index += 1; d.lastX = p.x
                } else if dx < -layout.gap * 0.6, d.index > 0 {
                    tune.swapAt(d.index, d.index - 1); d.index -= 1; d.lastX = p.x
                }
                dragging = d
            }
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

    private func play(message: String? = nil) {
        stop()
        let demo = TuneSmith.demo(tune, harmony: harmony)
        mood = .listening
        line = message ?? (harmonyOn ? "Here's your tune, with harmony in the left hand." : "Here's your tune so far!")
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

    private func staffFull() {
        mood = .thinking
        line = "The staff is full! Save your tune, or delete some notes to make room."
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
        play(message: changes.joined(separator: " "))
    }

    private func toggleHarmony() {
        harmonyOn.toggle()
        saved = false
        if harmonyOn {
            let names = TuneSmith.harmony(tune).map(\.name).joined(separator: " → ")
            play(message: "I added chords under your tune: \(names). Listen!")
        } else {
            line = "Harmony off. Just your tune now."
        }
    }

    private func save() {
        let name = player.name.map { "\($0)'s Pencil Tune" } ?? "My Pencil Tune"
        // Saving again overwrites the same piece, so edits don't pile up copies.
        let first = savedID == nil
        let id = savedID ?? Composer.prefix + UUID().uuidString.prefix(8).lowercased()
        let lesson = TuneSmith.lesson(tune, harmony: harmony, id: id, title: name)
        do { try PieceStore.save(lesson) } catch {
            mood = .oops
            line = "Oops, I couldn't save that. Try again?"
            return
        }
        savedID = id
        if first {
            modelContext.insert(LessonResult(lessonID: lesson.id, playedAt: Date(), stars: 1, accuracy: 1, wrongAttempts: 0,
                                             seconds: 0, profileID: player.currentID, mode: "compose", xp: 15))
            try? modelContext.save()
        }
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

    /// No room for another note before the right edge.
    var isFull: Bool { x(of: tune.count) > width - sp * 2.5 }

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

    /// Where a note's red ✕ sits in edit mode: above the head, away from the stem.
    func badge(of index: Int, tune: [SketchNote]) -> CGPoint {
        let n = tune[index]
        let up = SketchStaff.stemUp(n.step)
        return CGPoint(x: x(of: index) + (up ? -sp * 1.3 : sp * 1.3), y: y(ofStep: n.step) - sp * 1.4)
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
    let jiggle: Bool
    /// A palette note hovering over the staff: kind, x and snapped step.
    let ghost: (NoteSketch.Kind, CGFloat, Int)?

    var body: some View {
        TimelineView(.animation(paused: !jiggle)) { timeline in
            canvas(t: timeline.date.timeIntervalSinceReferenceDate)
        }
    }

    private func canvas(t: Double) -> some View {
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
                ledgers(ctx, step: n.step, x: x)
                var note = ctx
                if jiggle {
                    // Each note wiggles a little out of step with its neighbours.
                    let angle = sin(t * 18 + Double(i) * 1.7) * 0.05
                    note.translateBy(x: x, y: y)
                    note.rotate(by: .radians(angle))
                    note.translateBy(x: -x, y: -y)
                }
                NoteGlyph.draw(note, kind: n.kind, x: x, y: y, up: SketchStaff.stemUp(n.step), sp: sp, colour: colour)
                if jiggle {
                    let b = layout.badge(of: i, tune: tune)
                    let r = sp * 0.62
                    note.fill(Path(ellipseIn: CGRect(x: b.x - r, y: b.y - r, width: r * 2, height: r * 2)), with: .color(.red))
                    var cross = Path()
                    let k = r * 0.45
                    cross.move(to: CGPoint(x: b.x - k, y: b.y - k)); cross.addLine(to: CGPoint(x: b.x + k, y: b.y + k))
                    cross.move(to: CGPoint(x: b.x + k, y: b.y - k)); cross.addLine(to: CGPoint(x: b.x - k, y: b.y + k))
                    note.stroke(cross, with: .color(.white), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                }
                if showNames {
                    ctx.draw(Text(Piano.name(n.midi)).font(.system(size: sp * 0.8, weight: .semibold)).foregroundStyle(colour.opacity(0.8)),
                             at: CGPoint(x: x, y: layout.y(ofStep: -6) - sp * 0.2))
                }
            }
            // A palette note hovering over the staff, and where it would go.
            if let g = ghost {
                let (kind, gx, step) = g
                let index = layout.insertionIndex(atX: Double(gx))
                let caretX = layout.x(of: index) - layout.gap / 2
                var caret = Path()
                caret.move(to: CGPoint(x: caretX, y: layout.y(ofStep: -2)))
                caret.addLine(to: CGPoint(x: caretX, y: layout.y(ofStep: 22)))
                ctx.stroke(caret, with: .color(.accentColor), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [4, 5]))
                let y = layout.y(ofStep: step)
                ledgers(ctx, step: step, x: gx)
                NoteGlyph.draw(ctx, kind: kind, x: gx, y: y, up: SketchStaff.stemUp(step), sp: sp, colour: .accentColor.opacity(0.75))
                ctx.draw(Text(Piano.name(SketchStaff.midi(ofStep: step))).font(.system(size: sp, weight: .bold)).foregroundStyle(Color.accentColor),
                         at: CGPoint(x: gx + sp * 1.8, y: y))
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
        NoteGlyph.glyph(ctx, g, at: p, sp: layout.sp, colour: colour)
    }

    private func ledgers(_ ctx: GraphicsContext, step: Int, x: CGFloat) {
        for l in SketchStaff.ledgerSteps(for: step) {
            var p = Path()
            p.move(to: CGPoint(x: x - layout.sp, y: layout.y(ofStep: l)))
            p.addLine(to: CGPoint(x: x + layout.sp, y: layout.y(ofStep: l)))
            ctx.stroke(p, with: .color(.primary), lineWidth: 1.2)
        }
    }
}

/// Draws one note (head, dot, stem and flag) centred on its notehead.
enum NoteGlyph {
    static func draw(_ ctx: GraphicsContext, kind: NoteSketch.Kind, x: CGFloat, y: CGFloat, up: Bool, sp: CGFloat, colour: Color) {
        let head: MusicFont.Glyph = switch kind {
        case .whole: .noteheadWhole
        case .dottedHalf, .half: .noteheadHalf
        case .quarter, .eighth: .noteheadBlack
        }
        let headWidth = sp * 1.18
        glyph(ctx, head, at: CGPoint(x: x - headWidth / 2, y: y), sp: sp, colour: colour)
        if kind == .dottedHalf {
            glyph(ctx, .augmentationDot, at: CGPoint(x: x + headWidth * 0.75, y: y), sp: sp, colour: colour)
        }
        guard kind != .whole else { return }
        let stemX = up ? x + headWidth / 2 - 0.6 : x - headWidth / 2 + 0.6
        let tip = up ? y - sp * 3.5 : y + sp * 3.5
        var stem = Path()
        stem.move(to: CGPoint(x: stemX, y: y))
        stem.addLine(to: CGPoint(x: stemX, y: tip))
        ctx.stroke(stem, with: .color(colour), lineWidth: max(1.2, sp * 0.08))
        if kind == .eighth {
            glyph(ctx, up ? .flag8thUp : .flag8thDown, at: CGPoint(x: stemX - 0.7, y: tip), sp: sp, colour: colour)
        }
    }

    static func glyph(_ ctx: GraphicsContext, _ g: MusicFont.Glyph, at p: CGPoint, sp: CGFloat, colour: Color) {
        guard let (path, _) = MusicFont.path(g, staffSpace: sp) else { return }
        ctx.fill(path.applying(CGAffineTransform(translationX: p.x, y: p.y)), with: .color(colour))
    }
}

/// A single note for the palette and the type menu.
struct NoteTile: View {
    let kind: NoteSketch.Kind
    let size: CGFloat
    var highlighted = false

    var body: some View {
        Canvas { ctx, sz in
            let sp = sz.height / 5.2
            NoteGlyph.draw(ctx, kind: kind, x: sz.width / 2 - sp * 0.3, y: sz.height - sp * 0.9, up: true, sp: sp,
                           colour: highlighted ? .accentColor : .primary)
        }
        .frame(width: size * 0.8, height: size)
        .background(highlighted ? Color.accentColor.opacity(0.15) : .clear, in: .rect(cornerRadius: 10))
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
    let onLongPress: (CGPoint) -> Void
    /// Seconds of stillness before the ink is read as one note.
    var pause: Double = 0.9

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> PKCanvasView {
        let canvas = PKCanvasView()
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.isScrollEnabled = false
        // Chalky white marker: thick, textured, with a soft dark edge so it
        // shows up on the light staff. Light style keeps PencilKit from
        // flipping white ink to black in dark mode.
        canvas.overrideUserInterfaceStyle = .light
        canvas.tool = PKInkingTool(.crayon, color: .white, width: 22)
        canvas.layer.shadowColor = UIColor.black.cgColor
        canvas.layer.shadowOpacity = 0.55
        canvas.layer.shadowRadius = 2.5
        canvas.layer.shadowOffset = CGSize(width: 0, height: 1.5)
        canvas.delegate = context.coordinator
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        tap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.panned(_:)))
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        let hold = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.held(_:)))
        hold.minimumPressDuration = 0.45
        hold.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        hold.delegate = context.coordinator
        pan.delegate = context.coordinator
        canvas.addGestureRecognizer(tap)
        canvas.addGestureRecognizer(pan)
        canvas.addGestureRecognizer(hold)
        context.coordinator.fingerGestures = [tap, pan, hold]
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
    final class Coordinator: NSObject, PKCanvasViewDelegate, UIGestureRecognizerDelegate {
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
            let pause = parent.pause
            pending = Task { [weak self, weak canvas] in
                try? await Task.sleep(for: .seconds(pause))
                guard !Task.isCancelled, let self, let canvas else { return }
                let strokes = canvas.drawing.strokes.map { stroke in
                    stroke.path.interpolatedPoints(by: .distance(2)).map { $0.location.applying(stroke.transform) }
                }
                self.parent.onNote(strokes)
            }
        }

        // Starting another stroke means the note isn't finished yet: a slow
        // dot after a circle, or a stem after a head, stays part of it.
        func canvasViewDidBeginUsingTool(_ canvas: PKCanvasView) {
            pending?.cancel()
        }

        @objc func held(_ g: UILongPressGestureRecognizer) {
            if g.state == .began { parent.onLongPress(g.location(in: g.view)) }
        }

        // Hold, then slide: the long press starts edit mode and the pan moves the note.
        func gestureRecognizer(_ g: UIGestureRecognizer,
                                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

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


/// A picture of the scribble mark for each note type.
struct MarkIcon: View {
    let kind: NoteSketch.Kind

    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            let ink = GraphicsContext.Shading.color(.primary)
            let style = StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round)
            func circle(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
            }
            switch kind {
            case .quarter:
                ctx.fill(circle(w / 2, h / 2, w * 0.14), with: ink)
            case .eighth:
                var p = Path()
                p.move(to: CGPoint(x: w * 0.18, y: h * 0.5))
                p.addLine(to: CGPoint(x: w * 0.42, y: h * 0.78))
                p.addLine(to: CGPoint(x: w * 0.85, y: h * 0.2))
                ctx.stroke(p, with: ink, style: style)
            case .half:
                ctx.stroke(circle(w / 2, h / 2, w * 0.3), with: ink, style: style)
            case .dottedHalf:
                ctx.stroke(circle(w * 0.38, h / 2, w * 0.26), with: ink, style: style)
                ctx.fill(circle(w * 0.86, h / 2, w * 0.08), with: ink)
            case .whole:
                // A spiral: twice round.
                var p = Path()
                for i in 0...80 {
                    let t = Double(i) / 80 * 4 * .pi
                    let r = w * (0.36 - 0.12 * t / (4 * .pi))
                    let pt = CGPoint(x: w / 2 + r * cos(t), y: h / 2 + r * sin(t))
                    if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                }
                ctx.stroke(p, with: ink, style: style)
            }
        }
    }
}
