import PianoLessons
import SwiftData
import SwiftUI

/// Add or edit a player: a name, a colour, and the teacher they want:
/// Pip the songbird, Roo the kangaroo or Clyde the yeti.
struct ProfileEditor: View {
    enum Target: Identifiable {
        case new
        case edit(Profile)
        var id: String {
            switch self {
            case .new: "new"
            case .edit(let p): p.profileID.uuidString
            }
        }
    }

    let target: Target
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(PlayerState.self) private var player
    @State private var name = ""
    @State private var color: ProfileColor = .blue
    @State private var buddy: Buddy = .pip
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    BuddyPicker(selection: $buddy)
                        .listRowInsets(EdgeInsets(top: 12, leading: 8, bottom: 12, trailing: 8))
                } header: {
                    Text("Choose your teacher").font(.headline)
                }
                Section("Name") {
                    TextField("Name", text: $name)
                        .font(.title2)
                        .textInputAutocapitalization(.words)
                }
                Section("Colour") {
                    HStack(spacing: 18) {
                        ForEach(ProfileColor.allCases) { c in
                            Circle()
                                .fill(c.color)
                                .frame(width: 44, height: 44)
                                .overlay(Circle().stroke(Color.primary, lineWidth: c == color ? 4 : 0))
                                .onTapGesture { color = c }
                                .accessibilityLabel(c.rawValue)
                                .accessibilityAddTraits(c == color ? [.isButton, .isSelected] : .isButton)
                        }
                    }
                    .padding(.vertical, 6)
                }
                if case .edit = target {
                    Section {
                        Button("Delete player", role: .destructive) { confirmDelete = true }
                    } footer: {
                        Text("Their stars and practice history stay in the app but are no longer shown.")
                    }
                }
            }
            .navigationTitle(isNew ? "New player" : "Edit player")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .confirmationDialog("Delete \(name)?", isPresented: $confirmDelete) {
                Button("Delete", role: .destructive) { delete() }
            }
        }
        .onAppear {
            if case .edit(let p) = target {
                name = p.name
                color = ProfileColor(rawValue: p.colorName) ?? .blue
                buddy = p.buddy
            } else {
                color = ProfileColor.allCases.randomElement() ?? .blue
            }
        }
    }

    private var isNew: Bool { if case .new = target { true } else { false } }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        switch target {
        case .new:
            let p = Profile(name: trimmed, color: color, buddy: buddy)
            modelContext.insert(p)
            player.currentID = p.profileID
            // Straight into their first song (see HomeView).
            player.startFirstSong = true
        case .edit(let p):
            p.name = trimmed
            p.colorName = color.rawValue
            p.buddyID = buddy.rawValue
        }
        try? modelContext.save()
        dismiss()
    }

    private func delete() {
        if case .edit(let p) = target {
            modelContext.delete(p)
            try? modelContext.save()
        }
        dismiss()
    }
}

/// Three big cards, one per buddy. The chosen one cheers and says hello.
struct BuddyPicker: View {
    @Binding var selection: Buddy

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 14) {
                ForEach(Buddy.allCases) { b in card(b) }
            }
            SpeechBubble(text: selection.hello)
                .id(selection)
                .transition(.scale(scale: 0.9).combined(with: .opacity))
        }
        .animation(.spring(duration: 0.4, bounce: 0.35), value: selection)
    }

    private func card(_ b: Buddy) -> some View {
        let chosen = b == selection
        return Button {
            selection = b
        } label: {
            VStack(spacing: 6) {
                Pip(mood: chosen ? .cheering : .idle, size: 110, outfit: PipOutfit(), buddy: b)
                    .padding(.top, 8)
                Text(b.name).font(.display(28))
                Text(b.species.uppercased())
                    .font(.caption.weight(.heavy))
                    .foregroundStyle(.secondary)
                Text(b.pitch)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 250, alignment: .top)
            .background(RoundedRectangle(cornerRadius: 24).fill(Color.accentColor.opacity(chosen ? 0.14 : 0.04)))
            .overlay(RoundedRectangle(cornerRadius: 24).stroke(chosen ? Color.accentColor : .clear, lineWidth: 3))
            .scaleEffect(chosen ? 1.03 : 1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(b.name) the \(b.species)")
        .accessibilityAddTraits(chosen ? [.isSelected] : [])
    }
}
