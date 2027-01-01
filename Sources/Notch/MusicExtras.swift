import AppKit
import NotchCore
import SwiftUI

/// How far into the song you are. Drag or click to move.
struct ScrubBar: View {
    @ObservedObject var store: NotchStore
    let duration: Double
    let matte: Matte
    /// Goes back to nil by itself if the drag is interrupted.
    @GestureState private var dragged: Double?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            let position = min(max(0, dragged ?? store.position), duration)
            HStack(spacing: 6) {
                Text(clock(position)).frame(minWidth: 22, alignment: .leading)
                GeometryReader { area in
                    let width = max(1, area.size.width)
                    ZStack(alignment: .leading) {
                        Capsule().fill(matte.primary.opacity(0.15))
                        Capsule().fill(matte.primary.opacity(0.8)).frame(width: width * position / duration)
                    }
                    .frame(height: dragged == nil ? 3 : 5)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .updating($dragged) { value, dragged, _ in dragged = time(value.location.x, width) }
                        .onEnded { SongService.shared?.seek(to: time($0.location.x, width)) })
                }
                Text(clock(duration)).frame(minWidth: 22, alignment: .trailing)
            }
            .font(.system(size: 9.5).monospacedDigit())
            .foregroundStyle(matte.tertiary)
        }
        .frame(height: 14)
        // The mouse may slip off the panel in the middle of a drag.
        .onChange(of: dragged != nil) { _, dragging in store.holdOpen = dragging }
        .onDisappear { store.holdOpen = false }
    }

    private func time(_ x: CGFloat, _ width: CGFloat) -> Double {
        // The very end would skip to the next song.
        min(max(0, x / width) * duration, max(0, duration - 1))
    }
}

struct HeartButton: View {
    let heart: Heart
    let matte: Matte

    var body: some View {
        Button { SongService.shared?.toggleHeart() } label: {
            Image(systemName: heart == .on ? "heart.fill" : "heart")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(heart == .on ? Color(red: 0.12, green: 0.84, blue: 0.38) : heart == .off ? matte.secondary : matte.tertiary)
                .frame(width: 18, height: 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(heart == .on ? "Remove from Liked Songs" : heart == .off ? "Add to Liked Songs" : "Approve Notch again in your browser to like songs")
    }
}

/// The next few songs, shown while the mouse is on the album art.
struct UpNextView: View {
    let songs: [QueuedSong]
    let matte: Matte

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Up next").font(.system(size: 10.5, weight: .medium)).foregroundStyle(matte.tertiary)
            ForEach(Array(songs.enumerated()), id: \.offset) { _, song in
                VStack(alignment: .leading, spacing: 0) {
                    Text(song.name).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(matte.primary)
                    if !song.artist.isEmpty {
                        Text(song.artist).font(.system(size: 10)).foregroundStyle(matte.secondary)
                    }
                }
            }
        }
        .truncationMode(.tail)
    }
}

/// Tells when the mouse is over it, even though the panel is never the active window.
struct HoverArea: NSViewRepresentable {
    let changed: (Bool) -> Void

    func makeNSView(context: Context) -> Tracker { Tracker() }
    func updateNSView(_ view: Tracker, context: Context) { view.changed = changed }

    final class Tracker: NSView {
        var changed: (Bool) -> Void = { _ in }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        }

        override func mouseEntered(with event: NSEvent) { changed(true) }
        override func mouseExited(with event: NSEvent) { changed(false) }
    }
}
