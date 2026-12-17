import ShellCore
import SwiftUI

/// One job, shown by its real state: unsent, working, review, answer or failure.
/// Re-entered from Inbox, it resumes exactly where the job is.
struct JobView: View {
    @EnvironmentObject var model: AppModel
    let id: UUID

    var body: some View {
        Group {
            if let job = model.inbox.first(where: { $0.id == id }) ?? model.job(id) {
                switch job.status {
                case .awaitingReview?: ReviewView(job: job)
                case .unread?, .answered?: AnswerView(job: job)
                case .failed?, .expired?: FailedView(job: job)
                case .unsent? where job.pendingAsk == nil: UnsentView(job: job)
                default: WorkingView(job: job)
                }
            } else {
                Text("This was discarded.").foregroundStyle(.secondary)
            }
        }
        .onAppear { model.refresh(id) }
        .onDisappear { model.stopPolling(id) }
    }
}

struct WorkingView: View {
    @EnvironmentObject var model: AppModel
    let job: LocalJob

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                AgentMark(agent: model.agent(job.displayAgent), size: 36)
                Text(model.name(job.displayAgent)).font(.headline)
                // The actual step, from real state.
                Text(job.stepLabel).font(.body).multilineTextAlignment(.center)
                if job.server?.state == .working, let note = job.server?.progress, !note.isEmpty {
                    Text(note).font(.footnote).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center).contentTransition(.opacity)
                }
                if job.server?.state == .queued || job.server?.state == .working || job.pendingAsk != nil {
                    Text("You can leave. The reply will be in Inbox.")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                } else {
                    Text("You can leave. It will wait in Inbox.")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                Button("Done") { model.path = [] }
            }
        }
        .navigationTitle(job.stepLabel)
    }
}

struct UnsentView: View {
    @EnvironmentObject var model: AppModel
    let job: LocalJob

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                Text(job.notice ?? "Saved on watch").font(.headline).multilineTextAlignment(.center)
                Text("For \(model.name(job.selectedAgent)) · \(Int(job.durationSeconds)) s")
                    .font(.footnote).foregroundStyle(.secondary)
                if job.incomplete { StatusTag(text: "Incomplete") }
                Button("Retry") { model.retry(job.id) }.buttonStyle(.borderedProminent)
                Button("Discard", role: .destructive) {
                    Task { _ = await model.discard(job.id); model.path = [] }
                }
            }
        }
    }
}

struct FailedView: View {
    @EnvironmentObject var model: AppModel
    let job: LocalJob

    var body: some View {
        let err = job.localError ?? job.server?.error
        ScrollView {
            VStack(spacing: 8) {
                Text(job.status == .expired ? "Expired" : "Didn't finish").font(.headline)
                Text(err?.message ?? "Something went wrong.").multilineTextAlignment(.center)
                if err?.retryable == true || (job.phase != .server && job.localError == nil) {
                    Button("Retry") { model.retry(job.id) }.buttonStyle(.borderedProminent)
                }
                if job.status != .expired {
                    Button("Record again") { Task { await model.recordAgain(job.id) } }
                }
                Button("Discard", role: .destructive) {
                    Task { _ = await model.discard(job.id); model.path = [] }
                }
            }
        }
    }
}
