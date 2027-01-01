import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = NotchStore()
    private var window: NotchWindowController?
    private var services: [AnyObject] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        let bridge = ClaudeBridge(store: store)
        guard bridge.start() else {
            // Another copy already owns the socket.
            NSApp.terminate(nil)
            return
        }
        let config = Config.load()
        store.pinnedApps = config.pinnedApps
        window = NotchWindowController(store: store)
        services = [
            bridge,
            MusicService(store: store),
            AudioTap(store: store),
            OutputService(store: store),
            SongService(store: store),
            FaceTimeService(store: store),
            DiscordService(store: store),
            Mixer.shared,
            TickTickService(store: store),
            ClassService(store: store, config: config),
            GrokService(store: store),
            CodexService(store: store),
            UsageService(store: store),
            PeekService(store: store),
            ApprovalHotKeys(store: store),
        ]
        if config.notifications ?? true {
            services.append(NotificationService(store: store))
        }
    }
}
