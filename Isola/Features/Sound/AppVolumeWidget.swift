import SwiftUI

/// The panel's App Volume card: a slider and a mute button for each app making sound.
struct AppVolumeWidget: View {
    @Environment(AppVolumes.self) private var volumes

    var body: some View {
        VStack(spacing: 6) {
            if volumes.needsPermission {
                Button {
                    Permissions.openPrivacyPane("Privacy_AudioCapture")
                } label: {
                    Label("Allow Isola under System Audio Recording to change app volumes", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 10)).foregroundStyle(.yellow)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
            }
            if volumes.apps.isEmpty {
                Text("No app is playing sound")
                    .font(.system(size: 10)).foregroundStyle(.white.opacity(0.5))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 6) {
                        ForEach(volumes.apps) { AppVolumeRow(app: $0) }
                    }
                }
            }
        }
        .padding(8)
        .islandCard(width: IslandLayout.largeCard)
        .onAppear { volumes.watch(true) }
        .onDisappear { volumes.watch(false) }
    }
}

private struct AppVolumeRow: View {
    @Environment(AppVolumes.self) private var volumes
    let app: AppVolumes.App

    var body: some View {
        let level = volumes.level(of: app.id)
        HStack(spacing: 6) {
            Group {
                if let icon = app.icon { Image(nsImage: icon).resizable() } else { Image(systemName: "app.fill") }
            }
            .frame(width: 18, height: 18)
            .opacity(app.playing ? 1 : 0.5)
            Text(app.name)
                .font(.system(size: 10.5)).foregroundStyle(.white).lineLimit(1)
                .frame(width: 70, alignment: .leading)
            Slider(value: Binding(get: { Double(level) }, set: { volumes.setLevel(Float($0), for: app.id) }), in: 0...1)
                .controlSize(.mini)
                .accessibilityLabel("\(app.name) volume")
            Text("\(Int((level * 100).rounded()))%")
                .font(.system(size: 9.5).monospacedDigit()).foregroundStyle(.white.opacity(0.6))
                .frame(width: 30, alignment: .trailing)
            Button { volumes.toggleMute(app.id) } label: {
                Image(systemName: level == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 10)).foregroundStyle(level == 0 ? .red : .white.opacity(0.7))
                    .frame(width: 18, height: 18).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(level == 0 ? "Unmute" : "Mute")
            .accessibilityLabel(level == 0 ? "Unmute \(app.name)" : "Mute \(app.name)")
        }
    }
}
