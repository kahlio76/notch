import AppKit
import Combine
import NotchCore

/// The heart on the song that's playing.
enum Heart { case off, on, needsSignIn }

/// The extras a connected Spotify account adds to the music card: the heart and what's up next.
final class SongService {
    static private(set) weak var shared: SongService?
    private let store: NotchStore
    private var subscriptions = Set<AnyCancellable>()

    init(store: NotchStore) {
        self.store = store
        Self.shared = self
        store.$track.map { $0?.id }.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.store.heart = nil
                self?.store.upNext = []
                self?.load()
            }
            .store(in: &subscriptions)
        store.$hovering.removeDuplicates().filter { $0 }.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.load() }
            .store(in: &subscriptions)
    }

    /// Files of your own can't be liked.
    private var song: String? {
        store.track.map(\.id).flatMap { id in ["spotify:track:", "spotify:episode:"].contains { id.hasPrefix($0) } ? id : nil }
    }

    /// Only while the panel is open, so nothing is asked of Spotify for songs nobody looks at.
    private func load() {
        let account = SpotifyAccount.shared
        guard store.hovering, account.connected, let song else { return }
        loadQueue()
        guard account.canLike else { return store.heart = .needsSignIn }
        account.liked(song) { [weak self] liked in
            guard let self, self.song == song, let liked else { return }
            self.store.heart = liked ? .on : .off
        }
    }

    func loadQueue() {
        guard SpotifyAccount.shared.connected, let song else { return }
        SpotifyAccount.shared.queue { [weak self] queue in
            guard let self, self.song == song, let queue, self.store.upNext != queue else { return }
            self.store.upNext = queue
        }
    }

    func toggleHeart() {
        guard let song, let heart = store.heart else { return }
        guard heart != .needsSignIn else { return SpotifyAccount.shared.reconnect { [weak self] in self?.load() } }
        store.heart = heart == .on ? .off : .on
        SpotifyAccount.shared.setLiked(song, heart == .off) { [weak self] ok in
            guard !ok else { return }
            NSSound.beep()
            if self?.song == song { self?.store.heart = heart }
        }
    }

    func seek(to position: Double) {
        store.positionAnchor = (position, Date())
        if OutputService.shared?.elsewhere == true, SpotifyAccount.shared.connected {
            SpotifyAccount.shared.seek(to: position)
        } else {
            MusicService.send("set player position to " + String(format: "%.2f", position))
        }
    }
}
