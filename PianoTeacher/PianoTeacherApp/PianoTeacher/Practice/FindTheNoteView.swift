import PianoEar
import SwiftUI

/// Phase 1's goal screen: one note on the staff; it turns green when the
/// right key is played on the real piano.
struct FindTheNoteView: View {
    enum Pool: String, CaseIterable, Identifiable {
        case middleC = "Middle C position"
        case trebleOctave = "Right hand C to C"
        case bassOctave = "Left hand C to C"
        case wide = "Both hands"
        case blackKeys = "Sharps and flats"
        var id: String { rawValue }

        var notes: [Int] {
            switch self {
            case .middleC: return [60, 62, 64, 65, 67]
            case .trebleOctave: return [60, 62, 64, 65, 67, 69, 71, 72]
            case .bassOctave: return [48, 50, 52, 53, 55, 57, 59]
            case .wide: return [48, 50, 52, 53, 55, 57, 59, 60, 62, 64, 65, 67, 69, 71, 72]
            case .blackKeys: return Array(60...72)
            }
        }
        var keyboardRange: ClosedRange<Int> {
            switch self {
            case .bassOctave: return 43...65
            case .wide: return 43...79
            default: return 55...79
            }
        }
    }

    enum Feedback: Equatable {
        case waiting
        case correct
        case heard(Set<Int>)
    }

    @Environment(EarSession.self) private var ear
    @Environment(PlayerState.self) private var player
    @AppStorage("findTheNote.pool") private var pool: Pool = .middleC
    @AppStorage("showHelpers") private var showHelpers = true
    @State private var target = 60
    @State private var preferFlat = false
    @State private var feedback: Feedback = .waiting
    @State private var found = 0
    @State private var streak = 0
    @State private var isVisible = false

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Picker("Notes", selection: $pool) {
                    ForEach(Pool.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle("Helpers", isOn: $showHelpers).fixedSize()
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .glassCapsule()
            MicStatusBanner()

            GrandStaffView(chords: [[StaffNote(midi: target, mark: mark, preferFlat: preferFlat,
                                               onTrebleStaff: pool == .bassOctave ? false : nil)]])
                .scorePaper()
                .frame(maxHeight: .infinity)
                .animation(.easeOut(duration: 0.15), value: feedback)

            FeedbackPill(text: message,
                         tint: feedback == .correct ? .green : (wrongKeys.isEmpty ? nil : .orange),
                         symbol: feedback == .correct ? "checkmark.circle.fill" : "music.note")

            GlassGroup(spacing: 12) {
                HStack(spacing: 12) {
                    Label("\(found) found", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .padding(.horizontal, 18).padding(.vertical, 10).glassCapsule()
                    Label("streak \(streak)", systemImage: "flame.fill")
                        .foregroundStyle(streak > 0 ? .orange : .secondary)
                        .symbolEffect(.bounce, value: streak)
                        .padding(.horizontal, 18).padding(.vertical, 10).glassCapsule()
                }
                .font(.title3.bold())
                .contentTransition(.numericText())
                .animation(.snappy, value: found)
            }

            if showHelpers {
                PianoKeyboardView(range: pool.keyboardRange,
                                  expected: feedback == .correct ? [] : [target],
                                  correct: feedback == .correct ? [target] : [],
                                  wrong: wrongKeys,
                                  showNames: true)
                    .frame(height: 130)
                    .keyboardTray()
            }
        }
        .padding(24)
        .screenBackground(player.tint)
        .navigationTitle("Find the Note")
        .onAppear {
            isVisible = true
            ear.acquire()
            nextNote()
        }
        .onDisappear {
            isVisible = false
            ear.expect([])
            ear.release()
        }
        .countsAsPractice("findTheNote")
        .onChange(of: pool) { nextNote() }
        .onChange(of: ear.verdictSerial) { handle(ear.lastVerdict) }
    }

    private var wrongKeys: Set<Int> {
        if case .heard(let notes) = feedback { return notes }
        return []
    }

    private var mark: NoteMark {
        switch feedback {
        case .waiting: .normal
        case .correct: .correct
        case .heard: .wrong
        }
    }

    private var message: String {
        let name = noteName(target)
        switch feedback {
        case .waiting: return showHelpers ? "Play \(name)" : "Play this note"
        case .correct: return "Yes! That's \(name)."
        case .heard(let notes):
            let heard = notes.sorted().map(noteName).joined(separator: " and ")
            return showHelpers ? "I heard \(heard). Try \(name)." : "Not quite. Try again!"
        }
    }

    private func noteName(_ midi: Int) -> String {
        Piano.name(midi, preferFlats: preferFlat).replacingOccurrences(of: "#", with: "♯").replacingOccurrences(of: "b", with: "♭")
    }

    private func nextNote() {
        let candidates = pool.notes.filter { $0 != target }
        target = candidates.randomElement() ?? 60
        preferFlat = Piano.isBlack(target) && Bool.random()
        feedback = .waiting
        ear.expect([target])
    }

    private func handle(_ verdict: Verdict?) {
        guard let verdict, verdict.expected == [target], feedback != .correct else { return }
        if verdict.isCorrect {
            feedback = .correct
            found += 1
            streak += 1
            ear.expect([])   // judge nothing while celebrating
            Task {
                try? await Task.sleep(for: .milliseconds(900))
                if isVisible { nextNote() }
            }
        } else if !verdict.wrong.isEmpty {
            feedback = .heard(verdict.wrong)
            streak = 0
        }
    }
}
