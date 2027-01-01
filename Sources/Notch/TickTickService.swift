import AppKit
import Combine
import NotchCore

/// Gets tasks from the TickTick app over AppleScript when you open the notch, and checks them off.
/// It never opens TickTick by itself: with the app closed there's simply no line.
final class TickTickService {
    static private(set) weak var shared: TickTickService?
    private let store: NotchStore
    private var subscriptions = Set<AnyCancellable>()
    private var lastRead = Date.distantPast
    private var reading = false
    private var checking: [String: DispatchWorkItem] = [:]

    private static let bundleID = "com.TickTick.task.mac"
    /// Time to click again after a misclick, before TickTick hears about it.
    private static let undoTime: TimeInterval = 3
    private var running: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).isEmpty }

    init(store: NotchStore) {
        self.store = store
        Self.shared = self
        store.$hovering.removeDuplicates().filter { $0 }
            .sink { [weak self] _ in self?.read() }
            .store(in: &subscriptions)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)
            .filter { ($0.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier == Self.bundleID }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.store.tasks = [] }
            .store(in: &subscriptions)
    }

    private func read() {
        guard running, !reading, Date().timeIntervalSince(lastRead) > 20 else { return }
        reading = true
        Script.queue.async { [weak self] in
            let tasks = Self.fetch()
            DispatchQueue.main.async {
                guard let self else { return }
                self.reading = false
                self.lastRead = Date()
                guard let tasks, self.running else { return }
                if tasks != self.store.tasks { self.store.tasks = tasks }
            }
        }
    }

    /// Runs on the script queue.
    private static func fetch() -> [DueTask]? {
        let result = Script.run("""
        with timeout of 8 seconds
            tell application id "\(bundleID)" to return next7days tasks
        end timeout
        """)
        return result.output.flatMap { DueTask.parse(Data($0.utf8)) }
    }

    func open(_ task: DueTask) {
        store.dismissPanel()
        if let url = task.url { NSWorkspace.shared.open(url) }
    }

    /// Ticks the box now and tells TickTick a moment later. Clicking again in between takes it back.
    func toggle(_ task: DueTask) {
        if let work = checking.removeValue(forKey: task.id) {
            work.cancel()
            store.checkedTasks.remove(task.id)
            return
        }
        store.checkedTasks.insert(task.id)
        let work = DispatchWorkItem { [weak self] in self?.complete(task) }
        checking[task.id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.undoTime, execute: work)
    }

    private func complete(_ task: DueTask) {
        checking[task.id] = nil
        reading = true // keeps a read from landing halfway through
        Script.queue.async { [weak self] in
            // TickTick only has a toggle, so make sure it's still unfinished: if you already did it on
            // your phone, toggling would bring it back.
            let current = Self.fetch()
            var done = current != nil && !current!.contains { $0.id == task.id }
            if !done, current != nil, task.id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) {
                done = Script.run("tell application id \"\(Self.bundleID)\" to return (toggle task \"\(task.id)\") as string").output == "true"
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.reading = false
                if done {
                    self.store.tasks.removeAll { $0.id == task.id }
                    // TickTick can list a task for a moment after finishing it, so don't ask again yet.
                    self.lastRead = Date()
                } else {
                    self.lastRead = .distantPast
                    NSSound.beep()
                }
                self.store.checkedTasks.remove(task.id)
            }
        }
    }
}
