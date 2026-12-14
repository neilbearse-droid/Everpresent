import ShellCore
import SwiftUI

struct HomeView: View {
    @EnvironmentObject var model: AppModel
    @State private var crown: Double = 0

    var body: some View {
        let agent = model.roster.selected
        // No ScrollView here: on Home the Digital Crown changes the agent.
        VStack(spacing: 6) {
            // Selection: crown steps through the quick list; tap opens the full roster.
            Button { model.path.append(.agents) } label: {
                HStack(spacing: 8) {
                    AgentMark(agent: agent, size: 40)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(agent?.displayName ?? "Splinter")
                            .font(.title3.weight(.semibold))
                            .lineLimit(2).minimumScaleFactor(0.8)
                        Text(agent?.role ?? "")
                            .font(.footnote).foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Agent: \(agent?.displayName ?? "Splinter"). \(agent?.role ?? "")")
            .accessibilityHint("Opens the full roster. Turn the Digital Crown to change agent.")

            HStack(spacing: 4) {
                if model.rosterDemo || agent?.demo == true { StatusTag(text: "Demo") }
                if agent?.available == false { StatusTag(text: "Unavailable") }
                if model.followUpThread != nil { StatusTag(text: "Follow-up") }
            }

            Button {
                model.path = [.recording]
                Task { await model.startRecording() }
            } label: {
                Image(systemName: "mic.fill")
                    .font(.system(size: 30, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 56)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color(hex: agent?.accent ?? "#F2A93B"))
            .disabled(agent?.available == false)
            .accessibilityLabel("Record for \(agent?.displayName ?? "Splinter")")

            Button { model.path.append(.inbox) } label: {
                HStack {
                    Text("Inbox")
                    Spacer()
                    if model.pendingCount > 0 {
                        Text("\(model.pendingCount)").font(.body.monospacedDigit().weight(.semibold))
                    }
                }
            }
            .accessibilityLabel("Inbox, \(model.pendingCount) need attention")

            if let banner = model.banner {
                Text(banner).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
        .navigationTitle {
            HStack(spacing: 4) { ShellGlyph(); Text("Shell") }
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { model.path.append(.settings) } label: {
                    Image(systemName: "gearshape").accessibilityLabel("Settings")
                }
            }
        }
        .focusable()
        .digitalCrownRotation(
            $crown, from: -1000, through: 1000, by: 1, sensitivity: .low,
            isContinuous: false, isHapticFeedbackEnabled: true
        )
        .onChange(of: crown) { old, new in
            let delta = Int(new.rounded()) - Int(old.rounded())
            if delta != 0 { model.crownStep(delta > 0 ? 1 : -1) }
        }
    }
}

struct AgentListView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            ForEach(model.roster.ordered) { agent in
                Button {
                    model.select(agent.id)
                    dismiss()
                } label: {
                    HStack(spacing: 8) {
                        AgentMark(agent: agent, size: 30)
                        VStack(alignment: .leading) {
                            Text(agent.displayName).font(.headline)
                            Text(agent.available ? agent.role : "Unavailable: profile missing on the Mac")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        if agent.id == model.roster.selectedID {
                            Spacer()
                            Image(systemName: "checkmark").accessibilityLabel("Selected")
                        }
                    }
                }
                .disabled(!agent.available)
            }
            ForEach(model.rosterWarnings, id: \.self) { w in
                Text(w).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Agents")
    }
}
