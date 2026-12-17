import AVFoundation
import PianoLessons
import SwiftData
import SwiftUI

/// Then & Now: record yourself playing a piece, and later hear your first
/// take next to your latest. Hearing your own progress is the best motivator
/// there is.
struct ThenAndNowView: View {
    @Binding var path: [Route]
    @Environment(EarSession.self) private var ear
    @Environment(PlayerState.self) private var player
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Take.recordedAt) private var allTakes: [Take]
    @Query private var results: [LessonResult]

    @State private var piece: String?
    @State private var recording = false
    @State private var startedAt: Date?
    @State private var line = ""
    @State private var playback = TakePlayer()
    @State private var justSaved: UUID?
    /// A recording waiting for "delete it?".
    @State private var deleting: Take?

    private var takes: [Take] { allTakes.filter { player.owns($0.profileID) } }
    private var records: [PlayRecord] { results.filter { player.owns($0.profileID) }.map(\.record) }
    private var takeInfos: [ThenAndNow.TakeInfo] { takes.map { .init(pieceID: $0.pieceID, date: $0.recordedAt) } }

    /// Songs the kid has played, newest first, plus their own imported pieces.
    private var pieces: [(id: String, title: String)] {
        var seen = Set<String>()
        var out: [(String, String)] = []
        for r in records.sorted(by: { $0.date > $1.date }) where r.stars > 0 {
            guard let l = LessonLibrary.lesson(r.lessonID), l.kind == .song, !l.id.contains(":"), seen.insert(l.id).inserted else { continue }
            out.append((l.id, l.title))
        }
        for l in MyPieces.shared.all where seen.insert(l.id).inserted { out.append((l.id, l.title)) }
        return out
    }

    var body: some View {
        content
            .confirmationDialog("Delete this recording? You can't get it back.",
                                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible) {
                Button("Delete recording", role: .destructive) {
                    if let take = deleting {
                        playback.stop()
                        TakeStore.delete(take)
                        modelContext.delete(take)
                        try? modelContext.save()
                    }
                    deleting = nil
                }
                Button("Keep it", role: .cancel) { deleting = nil }
            }
    }

    @ViewBuilder private var content: some View {
        let suggestion = ThenAndNow.suggestion(records: records, takes: takeInfos)
        let pairs = ThenAndNow.pairs(takeInfos)
        HStack(alignment: .top, spacing: 24) {
            // Left: record.
            VStack(alignment: .leading, spacing: 18) {
                Text("🎙 Then & Now").font(.display(48))
                HStack(alignment: .top, spacing: 14) {
                    Pip(mood: recording ? .listening : (playback.playing ? .dancing : .talking), size: 100)
                    SpeechBubble(text: line.isEmpty ? (suggestion?.reason ?? "Pick a piece and record yourself. Future you will love hearing it!") : line)
                        .font(.title3)
                }
                if pieces.isEmpty {
                    Text("Finish a song on the path first, then come back to record it.")
                        .font(.headline).foregroundStyle(.secondary)
                } else {
                    Picker("Piece", selection: Binding(get: { piece ?? suggestion?.pieceID ?? pieces.first?.id }, set: { piece = $0 })) {
                        ForEach(pieces, id: \.id) { Text($0.title).tag(Optional($0.id)) }
                    }
                    .pickerStyle(.menu)
                    .font(.title3.bold())
                    .disabled(recording)
                    recordButton
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: 460)

            // Right: the library.
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !pairs.isEmpty {
                        Text("Then vs Now").font(.display(28))
                        ForEach(pairs, id: \.pieceID) { pair in pairCard(pair) }
                    }
                    Text("My recordings").font(.display(28))
                    if takes.isEmpty {
                        Text("No recordings yet.").foregroundStyle(.secondary)
                    }
                    ForEach(takes.reversed()) { take in takeRow(take) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(28)
        .screenBackground(player.tint)
        .navigationTitle("Then & Now")
        .onAppear { ear.acquire(); ear.expect([]) }
        .onDisappear {
            if recording { ear.stopRecording() }
            playback.stop()
            ear.release()
        }
        .countsAsPractice("record")
    }

    // MARK: Recording

    private var recordButton: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let elapsed = startedAt.map { context.date.timeIntervalSince($0) } ?? 0
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    recording ? ear.stopRecording() : record()
                } label: {
                    Label(recording ? "Stop" : "Record", systemImage: recording ? "stop.circle.fill" : "record.circle")
                        .font(.display(30))
                        .frame(maxWidth: .infinity)
                }
                .glassButton(prominent: true, tint: recording ? .red : player.tint)
                .disabled(!recording && (ear.status != .running || playback.playing))
                .voiceButton(recording ? "Stop" : "Record") { recording ? ear.stopRecording() : record() }
                if recording {
                    ProgressView(value: min(elapsed, ThenAndNow.maxSeconds), total: ThenAndNow.maxSeconds)
                        .tint(.red)
                    Text("Recording… \(Int(elapsed)) s. Play the whole piece, then tap Stop.")
                        .font(.headline).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func record() {
        guard let id = piece ?? ThenAndNow.suggestion(records: records, takes: takeInfos)?.pieceID ?? pieces.first?.id,
              let title = LessonLibrary.lesson(id)?.title else { return }
        playback.stop()
        recording = true
        startedAt = Date()
        line = "I'm listening. Take a breath, then play \(title) from the start."
        Task {
            let samples = await ear.record(seconds: ThenAndNow.maxSeconds)
            recording = false
            startedAt = nil
            guard samples.count > Int(ear.sampleRate * 2) else {
                line = "That was too short to keep. Try again when you're ready!"
                return
            }
            let take = Take(profileID: player.currentID, pieceID: id, title: title, seconds: 0)
            do {
                take.seconds = try TakeStore.save(samples, sampleRate: ear.sampleRate, to: take.url)
            } catch {
                line = "Hmm, I couldn't save that one. Try again?"
                return
            }
            modelContext.insert(take)
            modelContext.insert(LessonResult(lessonID: ThenAndNow.takeID(id), playedAt: Date(), stars: 1, accuracy: 1, wrongAttempts: 0,
                                             seconds: take.seconds, profileID: player.currentID, mode: "take", xp: ThenAndNow.xp))
            try? modelContext.save()
            justSaved = take.id
            let earlier = takes.filter { $0.pieceID == id && $0.id != take.id }
            line = earlier.isEmpty
                ? "Saved! That's your Day 1 take. Record it again in a couple of weeks and compare. +\(ThenAndNow.xp) XP"
                : "Saved! Tap Then vs Now to hear how far you've come. +\(ThenAndNow.xp) XP"
        }
    }

    // MARK: Library

    private func pairCard(_ pair: ThenAndNow.Pair) -> some View {
        let list = takes.filter { $0.pieceID == pair.pieceID }
        return HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(list.first?.title ?? pair.pieceID).font(.title3.bold())
                Text("\(pair.then.date.formatted(date: .abbreviated, time: .omitted)) → \(pair.now.date.formatted(date: .abbreviated, time: .omitted)) · \(pair.days) days")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Then vs Now", systemImage: "play.fill") {
                guard let first = list.first, let last = list.last else { return }
                line = "First, you on \(first.recordedAt.formatted(date: .abbreviated, time: .omitted))…"
                playback.playSequence([first.url, last.url]) { index in
                    line = index == 1 ? "And now, you today!" : ThenAndNow.reaction(days: pair.days)
                }
            }
            .glassButton(prominent: true, tint: .orange)
            .disabled(recording)
        }
        .padding(18)
        .glassPanel(cornerRadius: 22, tint: .orange)
    }

    private func takeRow(_ take: Take) -> some View {
        HStack(spacing: 14) {
            Button {
                playback.isPlaying(take.url) ? playback.stop() : playback.playSequence([take.url]) { _ in }
            } label: {
                Image(systemName: playback.isPlaying(take.url) ? "stop.fill" : "play.fill")
                    .font(.title2.bold()).frame(width: 48, height: 48)
            }
            .glassButton(tint: player.tint)
            .disabled(recording)
            VStack(alignment: .leading, spacing: 2) {
                Text(take.title).font(.headline)
                Text("\(take.recordedAt.formatted(date: .abbreviated, time: .shortened)) · \(Int(take.seconds)) s")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            if justSaved == take.id { Text("NEW").font(.caption.bold()).foregroundStyle(.orange) }
            Spacer()
            Button(role: .destructive) { deleting = take } label: { Image(systemName: "trash") }
            .buttonStyle(.borderless)
        }
        .padding(12)
        .glassPanel(cornerRadius: 18)
    }
}

/// Plays takes one after another through the speaker. The ear judges
/// nothing on this screen, so the iPad never hears itself as the kid.
@MainActor @Observable
final class TakePlayer: NSObject, AVAudioPlayerDelegate {
    private(set) var playing = false
    private var current: URL?
    private var queue: [URL] = []
    private var index = 0
    private var player: AVAudioPlayer?
    private var onNext: (Int) -> Void = { _ in }

    func isPlaying(_ url: URL) -> Bool { playing && current == url }

    func playSequence(_ urls: [URL], onNext: @escaping (Int) -> Void) {
        stop()
        queue = urls
        index = 0
        self.onNext = onNext
        playCurrent()
    }

    func stop() {
        player?.stop()
        player = nil
        playing = false
        current = nil
        queue = []
    }

    private func playCurrent() {
        guard index < queue.count, let p = try? AVAudioPlayer(contentsOf: queue[index]) else { stop(); return }
        p.delegate = self
        p.play()
        player = p
        current = queue[index]
        playing = true
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.index += 1
            self.onNext(self.index)
            if self.index < self.queue.count { self.playCurrent() } else { self.playing = false; self.current = nil }
        }
    }
}
