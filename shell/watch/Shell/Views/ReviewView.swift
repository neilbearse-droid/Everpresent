import ShellCore
import SwiftUI

/// Exactly what the Mac heard, before anything goes to Claude. Nothing is
/// auto-accepted: only Ask sends, and only the words shown here.
struct ReviewView: View {
    @EnvironmentObject var model: AppModel
    let job: LocalJob

    @State private var text = ""
    @State private var target = ""
    @State private var clarify: String?
    @State private var sending = false
    @State private var message: String?
    @State private var discardNotice: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    AgentMark(agent: model.agent(target), size: 24)
                    Text("To \(model.name(target))").font(.headline).lineLimit(1)
                }
                if job.incomplete || job.server?.incomplete == true {
                    StatusTag(text: "Incomplete clip")
                }

                Text(text)
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Transcript: \(text)")

                if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }

                Button {
                    Task { await send(confirmed: false) }
                } label: {
                    Text(sending ? "Sending" : "Ask").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(sending || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                // System text entry (dictation, Scribble, keyboard) where available.
                TextField("Edit", text: $text, axis: .vertical)
                    .onSubmit { model.saveDraft(job.id, text: text) }
                    .accessibilityLabel("Edit transcript")

                Button("Record again") { Task { await model.recordAgain(job.id) } }
                Button("Discard", role: .destructive) {
                    Task {
                        let started = await model.discard(job.id)
                        if started { discardNotice = "Discarded. The Mac had already started." }
                        model.path = []
                    }
                }
            }
        }
        .onAppear {
            text = job.transcriptForReview
            target = job.selectedAgent
        }
        .onChange(of: text) { _, new in
            if new != job.transcriptForReview { model.saveDraft(job.id, text: new) }
        }
        .confirmationDialog(
            "You said \(model.name(clarify)). Who should answer?",
            isPresented: Binding(get: { clarify != nil }, set: { if !$0 { clarify = nil } }),
            titleVisibility: .visible
        ) {
            if let who = clarify {
                Button("Ask \(model.name(who))") {
                    target = who
                    clarify = nil
                    Task { await send(confirmed: false) }
                }
                Button("Keep \(model.name(job.selectedAgent))") {
                    clarify = nil
                    Task { await send(confirmed: true) }
                }
            }
        }
    }

    private func send(confirmed: Bool) async {
        sending = true
        defer { sending = false }
        switch await model.ask(job.id, text: text, agent: target, confirmed: confirmed) {
        case .accepted?, .savedOffline?:
            HapticsBridge.success()
        case let .needsClarification(addressee)?:
            clarify = addressee
        case let .rejected(err)?:
            message = err.message
            HapticsBridge.failure()
        case nil:
            message = "Couldn't send. Try again."
        }
    }
}
