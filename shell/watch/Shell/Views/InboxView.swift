import ShellCore
import SwiftUI

struct InboxView: View {
    @EnvironmentObject var model: AppModel
    @State private var confirmClear = false
    @State private var refreshing = false

    var body: some View {
        List {
            if model.inbox.isEmpty {
                Text("Nothing here yet.").foregroundStyle(.secondary)
            }
            ForEach(model.inbox) { job in
                Button { model.path.append(.job(job.id)) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(model.name(job.displayAgent)).font(.headline).lineLimit(1)
                            Spacer()
                            Text(job.createdAt, style: .time).font(.footnote).foregroundStyle(.secondary)
                        }
                        // Status in words, so it never relies on colour.
                        Text(job.status?.label ?? "").font(.footnote.weight(.semibold))
                        // First line only: private content stays in the app.
                        Text(job.server?.summary ?? job.server?.transcript ?? job.stepLabel)
                            .font(.footnote).lineLimit(2).foregroundStyle(.secondary)
                    }
                }
                .swipeActions {
                    Button(role: .destructive) {
                        Task { _ = await model.discard(job.id) }
                    } label: { Label("Discard", systemImage: "trash") }
                }
            }
            Section {
                Button(refreshing ? "Refreshing" : "Refresh") {
                    Task {
                        refreshing = true
                        await model.activate()
                        refreshing = false
                    }
                }
                Button("Clear history", role: .destructive) { confirmClear = true }
            }
        }
        .navigationTitle("Inbox")
        .confirmationDialog("Clear all history on this watch and the Mac?", isPresented: $confirmClear) {
            Button("Clear history", role: .destructive) { Task { await model.clearHistory() } }
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List {
            Section("Mac") {
                Text(Preferences.serviceURL?.host ?? "Not set").font(.footnote)
                if let w = Preferences.workspace { Text("Workspace: \(w)").font(.footnote) }
            }
            Section("Privacy") {
                Text("Audio goes only to your Mac and is deleted once transcribed. Confirmed text and the relevant approved Dojo files leave the Mac for Claude. Deleting here cannot guarantee deletion by the provider. History is kept for 24 hours.")
                    .font(.footnote)
            }
            #if DEBUG
            Section("Sample clips (debug)") {
                ForEach(["donnie-cpl", "which-first", "splinter-hooks", "raph-unicode", "silence"], id: \.self) { name in
                    Button(name) { model.useSampleClip(name) }
                }
            }
            #endif
            Button("Unpair this watch", role: .destructive) { model.unpair() }
        }
        .navigationTitle("Settings")
    }
}

struct PairingView: View {
    @EnvironmentObject var model: AppModel
    @State private var url = Preferences.serviceURL?.absoluteString ?? ""
    @State private var code = ""
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                HStack(spacing: 4) { ShellGlyph(); Text("Shell").font(.headline) }
                Text("On the Mac, run pair. Enter the Watch address and code it shows.")
                    .font(.footnote).multilineTextAlignment(.center)
                TextField("your-mac.your-tailnet.ts.net", text: $url)
                TextField("Pairing code", text: $code)
                if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
                Button(busy ? "Pairing" : "Pair") {
                    Task {
                        busy = true
                        error = await model.pair(serviceURL: url, code: code)
                        busy = false
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(busy || code.count < 8)
            }
        }
    }
}
