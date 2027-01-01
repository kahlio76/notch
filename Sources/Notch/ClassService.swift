import EventKit
import MapKit
import NotchCore

/// Watches the Mac's calendars for classes and counts down in the notch once it's time to walk there.
final class ClassService {
    private let store: NotchStore
    private let events = EKEventStore()
    private let walks: WalkTimes
    private let home: String?
    private var timer: Timer?
    private var meetings: [ClassMeeting] = []
    private var lastLoad = Date.distantPast

    init(store: NotchStore, config: Config) {
        self.store = store
        home = config.home
        walks = WalkTimes(latitude: config.latitude, longitude: config.longitude)
        events.requestFullAccessToEvents { [weak self] granted, _ in
            guard granted else { return }
            DispatchQueue.main.async { self?.start() }
        }
    }

    private func start() {
        events.refreshSourcesIfNecessary()
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: events, queue: .main) { [weak self] _ in
            self?.lastLoad = .distantPast
            self?.update()
        }
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in self?.update() }
        timer?.tolerance = 2
        update()
    }

    private func load(_ now: Date) {
        lastLoad = now
        let day = events.predicateForEvents(withStart: now.addingTimeInterval(-6 * 3600), end: now.addingTimeInterval(12 * 3600), calendars: nil)
        meetings = events.events(matching: day).filter { !$0.isAllDay && $0.status != .canceled }.compactMap {
            ClassMeeting(title: $0.title ?? "", location: $0.location, start: $0.startDate, end: $0.endDate)
        }
    }

    private func update() {
        let now = Date()
        if now.timeIntervalSince(lastLoad) > 900 { load(now) }
        var leaving: Leaving?
        if let walk = ClassWalk.next(in: meetings, at: now), walk.meeting.start.timeIntervalSince(now) < 3600 {
            let time = walks.time(from: walk.from ?? home, to: walk.meeting.building)
            leaving = Leaving(walk, walking: time ?? WalkTimes.fallback, guessed: time == nil, at: now)
        }
        if leaving != store.leaving { store.leaving = leaving }
    }
}

/// Walking times from Apple Maps, remembered between launches.
final class WalkTimes {
    /// The guess when there's no time from Maps.
    static let fallback: TimeInterval = 15 * 60
    private static let key = "walkTimes"
    private let center: CLLocationCoordinate2D
    private var known = UserDefaults.standard.dictionary(forKey: key) as? [String: Double] ?? [:]
    private var lastTry: [String: Date] = [:]

    init(latitude: Double, longitude: Double) {
        center = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    /// Nil until Maps answers, and when there's no telling where you are.
    func time(from: String?, to: String) -> TimeInterval? {
        guard let from else { return nil }
        let route = from + " > " + to
        if let time = known[route] { return time }
        if Date().timeIntervalSince(lastTry[route] ?? .distantPast) > 300 {
            lastTry[route] = Date()
            Task { @MainActor in
                guard let time = await self.ask(from: from, to: to) else { return }
                self.known[route] = time
                UserDefaults.standard.set(self.known, forKey: Self.key)
            }
        }
        return nil
    }

    @MainActor func ask(from: String, to: String) async -> TimeInterval? {
        guard let start = await place(from), let end = await place(to) else { return nil }
        let request = MKDirections.Request()
        request.source = start
        request.destination = end
        request.transportType = .walking
        return try? await MKDirections(request: request).calculateETA().expectedTravelTime
    }

    @MainActor private func place(_ name: String) async -> MKMapItem? {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = name
        request.region = MKCoordinateRegion(center: center, latitudinalMeters: 5000, longitudinalMeters: 5000)
        let found = try? await MKLocalSearch(request: request).start().mapItems.first
        // Maps would rather name a place two towns over than nothing at all.
        guard let found, let location = found.placemark.location,
              location.distance(from: CLLocation(latitude: center.latitude, longitude: center.longitude)) < 5000 else { return nil }
        return found
    }
}
