import SwiftData
import SwiftUI

/// Add or edit a player: a name and a colour.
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
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            Form {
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
            let p = Profile(name: trimmed, color: color)
            modelContext.insert(p)
            player.currentID = p.profileID
        case .edit(let p):
            p.name = trimmed
            p.colorName = color.rawValue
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
