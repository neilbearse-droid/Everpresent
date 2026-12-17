import ShellCore
import SwiftUI

/// Recommendation first, then details on request. The Digital Crown scrolls.
/// Scroll position is kept per job across wrist-down and relaunch.
struct AnswerView: View {
    @EnvironmentObject var model: AppModel
    let job: LocalJob

    @State private var showDetails = false
    @SceneStorage("answer.scroll") private var savedScroll = ""

    private var dto: JobDTO? { job.server }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        AgentMark(agent: model.agent(job.displayAgent), size: 24)
                        Text(model.name(job.displayAgent)).font(.headline).lineLimit(1)
                    }
                    .id("top")
                    if job.selectedAgent != job.displayAgent {
                        Text("Splinter assigned this to \(model.name(job.displayAgent)).")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if dto?.isMock == true { StatusTag(text: "Demo reply") }

                    Text(dto?.summary ?? "")
                        .font(.title3.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                        .id("summary")

                    if let gaps = dto?.dataGaps, !gaps.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Data gaps").font(.footnote.weight(.semibold))
                            ForEach(gaps, id: \.self) { Text("• \($0)").font(.footnote) }
                        }
                        .id("gaps")
                    }
                    if let date = dto?.snapshotDate {
                        Text("Data as of \(date)").font(.footnote)
                    }

                    if showDetails, let details = dto?.details, !details.isEmpty {
                        ForEach(Array(details.components(separatedBy: "\n").enumerated()), id: \.offset) { i, line in
                            if !line.isEmpty {
                                Text(line).font(.body).fixedSize(horizontal: false, vertical: true)
                                    .id("p\(i)")
                                    .onAppear { savedScroll = "\(job.id.uuidString)|p\(i)" }
                            }
                        }
                    } else if dto?.details?.isEmpty == false {
                        Button("Details") { showDetails = true }
                    }

                    Button("Follow up") { model.followUp(job) }.buttonStyle(.borderedProminent)
                    Button("New conversation") {
                        model.newConversation()
                        model.path = []
                    }
                    if dto?.actionStatus == "draft" {
                        Text("Draft only. Nothing was changed.").font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Text("Advice only. Nothing was changed.").font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .onAppear {
                model.markRead(job.id)
                let parts = savedScroll.split(separator: "|").map(String.init)
                if parts.count == 2, parts[0] == job.id.uuidString {
                    showDetails = true
                    DispatchQueue.main.async { proxy.scrollTo(parts[1], anchor: .top) }
                }
            }
        }
    }
}
