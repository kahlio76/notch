import AppKit
import NotchCore
import SwiftUI

private let speakingGreen = Color(red: 0.2, green: 0.82, blue: 0.45)

/// Profile pictures, fetched once each.
final class AvatarCache: ObservableObject {
    static let shared = AvatarCache()
    @Published private var images: [URL: NSImage] = [:]
    private var asked: Set<URL> = []

    func image(_ url: URL?) -> NSImage? {
        guard let url else { return nil }
        if let image = images[url] { return image }
        if asked.insert(url).inserted {
            URLSession.shared.dataTask(with: url) { data, _, _ in
                let image = data.flatMap(NSImage.init(data:))
                DispatchQueue.main.async {
                    // A failed download may be tried again next time.
                    if let image { self.images[url] = image } else { self.asked.remove(url) }
                }
            }.resume()
        }
        return nil
    }
}

/// A round picture, or initials, with a green ring while that person talks.
struct AvatarView: View {
    let person: CallPerson
    let size: CGFloat
    @ObservedObject private var cache = AvatarCache.shared

    var body: some View {
        Group {
            if let image = cache.image(person.avatar) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    Self.color(person.id)
                    Text(person.name.prefix(1).uppercased())
                        .font(.system(size: size * 0.45, weight: .semibold, design: .rounded)).foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .opacity(person.muted ? 0.5 : 1)
        .overlay { Circle().stroke(speakingGreen, lineWidth: 2).padding(-2.5).opacity(person.speaking ? 1 : 0) }
        .animation(.easeOut(duration: 0.12), value: person.speaking)
    }

    /// Swift's own hash changes every launch, so add up the characters instead.
    private static func color(_ id: String) -> Color {
        let sum = id.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return Color(hue: Double(sum % 360) / 360, saturation: 0.5, brightness: 0.62)
    }
}

/// The left side of the compact notch during a call: who's talking, or who last did.
struct CallBadge: View {
    let call: Call

    var body: some View {
        let people = call.spotlight
        if people.isEmpty {
            Image(systemName: "phone.fill").font(.system(size: 12)).foregroundStyle(speakingGreen)
        } else {
            HStack(spacing: 5) {
                ForEach(people) { AvatarView(person: $0, size: people.count > 1 ? 13 : 20) }
            }
        }
    }
}

/// Everyone on the call, along the top of the open panel.
struct CallRow: View {
    let call: Call
    @Environment(\.colorScheme) private var scheme
    private static let discord = appIcon("com.hnc.Discord")
    private static let faceTime = appIcon("com.apple.FaceTime")

    private static func appIcon(_ id: String) -> NSImage? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { NSWorkspace.shared.icon(forFile: $0.path) }
    }

    /// A big channel doesn't fit, so whoever is talking comes first and the rest are counted.
    private var shown: [CallPerson] {
        guard call.people.count > 7 else { return call.people }
        // You stay in view, so your mute button does too.
        let others = call.people.filter { $0.id != call.me }
        return Array((call.people.filter { $0.id == call.me } + others.filter(\.speaking) + others.filter { !$0.speaking }).prefix(6))
    }

    var body: some View {
        let matte = Matte(scheme: scheme)
        let hidden = call.people.count - shown.count
        HStack(spacing: 10) {
            if let icon = call.app == .discord ? Self.discord : Self.faceTime {
                Image(nsImage: icon).resizable().interpolation(.high).frame(width: 24, height: 24)
            }
            Text(call.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(matte.primary)
                .lineLimit(1).frame(maxWidth: 120, alignment: .leading).fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 4)
            HStack(spacing: 4) {
                ForEach(shown) { person in
                    let mine = person.id == call.me
                    VStack(spacing: 4) {
                        AvatarView(person: person, size: 24)
                            .overlay(alignment: .bottomTrailing) {
                                if person.muted {
                                    Image(systemName: "mic.slash.fill").font(.system(size: 7, weight: .bold)).foregroundStyle(.white)
                                        .frame(width: 12, height: 12).background(Circle().fill(Color(red: 0.85, green: 0.27, blue: 0.27)))
                                        .offset(x: 3, y: 2)
                                }
                            }
                        Text(person.name).font(.system(size: 9.5, weight: person.speaking ? .semibold : .regular))
                            .foregroundStyle(person.speaking ? matte.primary : matte.secondary)
                            .lineLimit(1).truncationMode(.tail)
                    }
                    .frame(width: 52)
                    .contentShape(Rectangle())
                    .onTapGesture { if mine { DiscordService.shared?.toggleMute() } }
                    .help(mine ? person.muted ? "Unmute yourself" : "Mute yourself" : person.name)
                }
                if hidden > 0 {
                    Text("+\(hidden)").font(.system(size: 11, weight: .medium)).foregroundStyle(matte.secondary).frame(width: 30)
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(matte.card))
    }
}
