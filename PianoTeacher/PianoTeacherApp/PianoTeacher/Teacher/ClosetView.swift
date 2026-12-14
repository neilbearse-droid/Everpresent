import PianoLessons
import SwiftData
import SwiftUI

/// Pip's closet: everything Pip can wear, unlocked with XP. Tap to put an
/// item on or take it off.
struct ClosetView: View {
    @Environment(PlayerState.self) private var player
    @Environment(\.dismiss) private var dismiss
    @Query private var results: [LessonResult]

    var body: some View {
        let xp = results.filter { player.owns($0.profileID) }.reduce(0) { $0 + $1.xp }
        HStack(spacing: 36) {
            VStack(spacing: 18) {
                Pip(mood: .cheering, size: 230)
                Text("\(xp) XP all time").font(.title2.bold().monospacedDigit())
                if let next = Wardrobe.next(afterXP: xp) {
                    VStack(spacing: 6) {
                        Text("Next: \(next.name)").font(.headline)
                        GlassProgress(value: Double(xp) / Double(next.xp), tint: .yellow,
                                      trailing: "\(next.xp - xp) to go")
                    }
                    .frame(width: 300)
                } else {
                    Text("\(player.buddy.name) has everything! 👑").font(.headline)
                }
                Button("Take everything off", systemImage: "arrow.uturn.backward") {
                    withAnimation(.bouncy) { player.outfit = PipOutfit() }
                }
                .glassButton()
            }
            .frame(width: 340)

            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HStack {
                        Text("\(player.buddy.name)'s Closet").font(.display(40))
                        Spacer()
                        Button("Done") { dismiss() }.glassButton(prominent: true, tint: .green)
                    }
                    ForEach(OutfitSlot.allCases, id: \.self) { slot in
                        Text(title(slot)).font(.title3.bold()).foregroundStyle(.secondary)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16)], spacing: 16) {
                            ForEach(Wardrobe.items.filter { $0.slot == slot }) { item in
                                itemCard(item, unlocked: item.xp <= xp)
                            }
                        }
                    }
                }
                .padding(.vertical, 28)
            }
            .scrollIndicators(.hidden)
        }
        .padding(.horizontal, 32)
        .screenBackground(player.tint)
    }

    private func title(_ slot: OutfitSlot) -> String {
        switch slot {
        case .head: "Hats"
        case .eyes: "Glasses"
        case .neck: "Neckwear"
        }
    }

    private func itemCard(_ item: WardrobeItem, unlocked: Bool) -> some View {
        let wearing = player.outfit[item.slot] == item.id
        return Button {
            withAnimation(.bouncy) { player.outfit.toggle(item) }
        } label: {
            VStack(spacing: 8) {
                ZStack {
                    // A Pip-sized preview showing just this item.
                    Circle().fill(Pip.yellow.opacity(unlocked ? 0.35 : 0.12)).frame(width: 96, height: 96)
                    PipOutfitView(outfit: preview(item), s: 110)
                        .offset(y: item.slot == .head ? 50 : (item.slot == .neck ? -16 : 10))
                        .opacity(unlocked ? 1 : 0.25)
                        .frame(width: 110, height: 110)
                        .clipped()
                    if !unlocked {
                        Image(systemName: "lock.fill").font(.title).foregroundStyle(.secondary)
                    }
                }
                Text(item.name).font(.headline)
                Text(unlocked ? (wearing ? "Wearing" : "Tap to wear") : "\(item.xp) XP")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(wearing ? Color.green : Color.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .glassPanel(cornerRadius: 24, tint: wearing ? .green : nil, interactive: unlocked)
        }
        .buttonStyle(PressScale())
        .disabled(!unlocked)
    }

    private func preview(_ item: WardrobeItem) -> PipOutfit {
        var o = PipOutfit()
        o[item.slot] = item.id
        return o
    }
}
