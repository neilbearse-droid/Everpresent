import SwiftUI

/// The home screen for a player who has never played: one giant button.
struct FirstSongHero: View {
    let name: String
    let action: () -> Void
    @Environment(PlayerState.self) private var player

    var body: some View {
        Button(action: action) {
            HStack(spacing: 30) {
                Pip(mood: .cheering, size: 200)
                VStack(alignment: .leading, spacing: 12) {
                    Text("Hi \(name)! Let's play your first song").font(.display(44))
                        .fixedSize(horizontal: false, vertical: true)
                    Text("About five minutes, start to finish. No reading music: \(player.buddy.name) shows you where every finger goes.")
                        .font(.title3.weight(.semibold)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Label("Start", systemImage: "play.fill")
                        .font(.title.weight(.heavy))
                        .padding(.horizontal, 30).padding(.vertical, 12)
                        .foregroundStyle(.white)
                        .background(Capsule().fill(player.tint.gradient))
                        .padding(.top, 6)
                }
                Spacer(minLength: 0)
            }
            .padding(34)
            .frame(maxWidth: .infinity)
            .glassPanel(cornerRadius: 36, tint: player.tint.opacity(0.25), interactive: true)
        }
        .buttonStyle(PressScale())
        .voiceButton("Start", action: action)
    }
}

/// The very first launch: nobody has a profile yet.
struct WelcomeHero: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 30) {
                HStack(spacing: -30) {
                    Pip(mood: .cheering, size: 150, buddy: .pip)
                    Pip(mood: .cheering, size: 150, buddy: .roo)
                    Pip(mood: .cheering, size: 150, buddy: .clyde)
                }
                VStack(alignment: .leading, spacing: 12) {
                    Text("Let's learn piano!").font(.display(48))
                    Text("Tap here, add your name and pick your teacher. Your first song is five minutes away.")
                        .font(.title3.weight(.semibold)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Label("Add my name", systemImage: "person.crop.circle.badge.plus")
                        .font(.title.weight(.heavy))
                        .padding(.horizontal, 30).padding(.vertical, 12)
                        .foregroundStyle(.white)
                        .background(Capsule().fill(Color.blue.gradient))
                        .padding(.top, 6)
                }
                Spacer(minLength: 0)
            }
            .padding(34)
            .frame(maxWidth: .infinity)
            .glassPanel(cornerRadius: 36, tint: .blue.opacity(0.2), interactive: true)
        }
        .buttonStyle(PressScale())
    }
}
