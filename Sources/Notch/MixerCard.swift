import SwiftUI

/// A volume slider for each app that has made sound.
struct MixerCard: View {
    @ObservedObject var mixer = Mixer.shared
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let matte = Matte(scheme: scheme)
        let apps = mixer.apps
        Card {
            if mixer.needsPermission {
                message("Notch needs to hear other apps to turn them down", matte) {
                    Button("Allow…") { mixer.askPermission() }.controlSize(.small)
                }
            } else if apps.isEmpty {
                message("Apps show up here once they play sound", matte) { EmptyView() }
            } else {
                ScrollView(.vertical) {
                    VStack(spacing: 6) { ForEach(apps) { row($0, matte) } }
                }
                .scrollIndicators(.automatic)
            }
        }
    }

    private func message<Extra: View>(_ text: String, _ matte: Matte, @ViewBuilder extra: () -> Extra) -> some View {
        VStack(spacing: 8) {
            Text(text).font(.system(size: 12)).foregroundStyle(matte.secondary)
            extra()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func row(_ app: MixerApp, _ matte: Matte) -> some View {
        HStack(spacing: 10) {
            if let icon = app.icon { Image(nsImage: icon).resizable().interpolation(.high).frame(width: 20, height: 20) }
            Text(app.name).font(.system(size: 12, weight: .medium)).foregroundStyle(app.playing ? matte.primary : matte.secondary)
                .lineLimit(1).frame(width: 120, alignment: .leading)
            IconButton(symbol: app.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill", color: matte.secondary,
                       help: app.volume == 0 ? "Back to full volume" : "Mute \(app.name)") {
                mixer.setVolume(app.volume == 0 ? 1 : 0, for: app.id)
            }
            Slider(value: Binding(get: { app.volume }, set: { mixer.setVolume($0, for: app.id) }), in: 0...1)
                .controlSize(.small)
            Text("\(Int((app.volume * 100).rounded()))%").font(.system(size: 11).monospacedDigit()).foregroundStyle(matte.tertiary)
                .frame(width: 36, alignment: .trailing)
        }
        .frame(height: 24)
    }
}
