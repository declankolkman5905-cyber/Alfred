import Foundation
import CoreLocation
import UserNotifications

/// The rules, kept pure so they can be reasoned about and tested without a phone.
enum ArrivalRules {
    static let cooldown: TimeInterval = 6 * 3600
    static let radius: CLLocationDistance = 150
    static let bestHomeAccuracy: CLLocationDistance = 50

    /// At most one brief per 6 hours. A clock that went backwards fails closed (no brief).
    static func shouldBrief(last: Date?, now: Date) -> Bool {
        guard let last else { return true }
        let elapsed = now.timeIntervalSince(last)
        return elapsed >= cooldown
    }

    /// A home point is accepted only from a fix that is both valid and tight.
    static func homeFixOK(accuracy: CLLocationAccuracy) -> Bool {
        accuracy >= 0 && accuracy <= bestHomeAccuracy
    }
}

/// Welcomes the owner home. Opt-in; watches one 150 m circle with CLMonitor (no continuous GPS).
/// Monitoring runs only while the toggle is on, a home is set and "Always" location is granted.
@MainActor
final class ArrivalBriefManager: ObservableObject {
    static let shared = ArrivalBriefManager()

    /// A line in the butler's voice for Settings; empty when all is well.
    @Published var status = ""

    private static let monitorId = "jarvis.arrival.home"
    private static let notifId = "jarvis.arrival.brief"
    private static let lastKey = "jarvis.arrival.last"

    private let settings = Settings.shared
    private var monitor: CLMonitor?
    private var loop: Task<Void, Never>?
    private var wasInside: Bool?   // nil until the first event after arming; that event only sets the baseline
    private static let insideKey = "jarvis.arrival.inside"   // in or out of the home circle, kept across launches; no coordinates
    private var graceUntil = Date.distantPast
    private var wantsOn = false      // the owner tapped on and we are waiting for "Always"

    // MARK: entry points

    /// At launch: resume only if everything is still in place; otherwise switch off and say why.
    func setup() {
        guard settings.arrivalBriefOn else { return }
        if canMonitor { arm(userInitiated: false) } else {
            settings.arrivalBriefOn = false
            status = "Always location or your home point is gone, master, so the arrival brief is off."
        }
    }

    func setToggle(_ on: Bool) {
        wantsOn = false
        guard on else {
            settings.arrivalBriefOn = false
            status = ""
            disarm()
            return
        }
        guard settings.hasHomeLocation else {
            status = "Please set your home first, master."
            return
        }
        switch LocationService.shared.authorization {
        case .authorizedAlways:
            enable()
        case .denied, .restricted:
            status = "Location is off for me, master. Please allow Always in Settings, Alfred, Location."
        default:
            wantsOn = true
            status = "I need Always location to greet you at home, master. Please choose Always when asked."
            LocationService.shared.requestAlwaysPermission()
        }
    }

    func authorizationChanged() {
        let auth = LocationService.shared.authorization
        if wantsOn {
            if auth == .authorizedAlways { wantsOn = false; enable() }
            else if auth == .denied || auth == .restricted {
                wantsOn = false
                status = "Location is off for me, master. Please allow Always in Settings, Alfred, Location."
            }
        } else if settings.arrivalBriefOn && auth != .authorizedAlways {
            settings.arrivalBriefOn = false
            status = "Always location was withdrawn, master, so the arrival brief is off."
            disarm()
        }
    }

    /// Uses a fresh, tight fix; refuses a loose one rather than watch the wrong place.
    func setHomeToCurrentLocation() async -> String {
        guard let fix = await LocationService.shared.preciseFix() else {
            status = "I could not find where you are, master. Please allow location for Alfred and try again."
            return status
        }
        guard ArrivalRules.homeFixOK(accuracy: fix.horizontalAccuracy) else {
            status = "I cannot place you closely enough, master. Please step outside and try again."
            return status
        }
        return keepHome(fix.coordinate.latitude, fix.coordinate.longitude)
    }

    func keepHome(_ lat: Double, _ lon: Double, save: (Double, Double) -> Bool = Settings.saveHome) -> String {
        guard settings.setHome(lat, lon, save: save) else {
            status = "I could not save your home, master. Please unlock your phone and try again."
            return status
        }
        status = "Home is set, master."
        if settings.arrivalBriefOn { arm(userInitiated: true) }
        return status
    }

    // MARK: monitoring

    private var canMonitor: Bool {
        settings.arrivalBriefOn && settings.hasHomeLocation && LocationService.shared.authorization == .authorizedAlways
    }

    private func enable() {
        settings.arrivalBriefOn = true
        status = ""
        Task { await Notify.requestPermission() }
        arm(userInitiated: true)
    }

    /// Replaces any old condition with the current home, and makes sure one event loop is running.
    private func arm(userInitiated: Bool) {
        guard canMonitor else { return }
        if userInitiated { graceUntil = Date().addingTimeInterval(30) }   // being home when switched on is not an arrival
        // Arming from the toggle or a new home starts fresh; at launch, remember whether he was home before.
        wasInside = userInitiated ? nil : UserDefaults.standard.object(forKey: Self.insideKey) as? Bool
        if userInitiated { UserDefaults.standard.removeObject(forKey: Self.insideKey) }
        let center = CLLocationCoordinate2D(latitude: settings.homeLat, longitude: settings.homeLon)
        let previous = loop
        loop = Task { [weak self] in
            previous?.cancel()
            guard let self else { return }
            let m: CLMonitor
            if let existing = self.monitor { m = existing } else {
                m = await CLMonitor("jarvis.arrival")
                self.monitor = m
            }
            await m.remove(Self.monitorId)
            if Task.isCancelled { return }
            await m.add(CLMonitor.CircularGeographicCondition(center: center, radius: ArrivalRules.radius), identifier: Self.monitorId)
            do {
                for try await event in await m.events {
                    if Task.isCancelled { return }
                    guard event.identifier == Self.monitorId else { continue }
                    let inside: Bool
                    switch event.state {
                    case .satisfied: inside = true
                    case .unsatisfied: inside = false
                    default: continue
                    }
                    let was = self.wasInside
                    self.wasInside = inside
                    UserDefaults.standard.set(inside, forKey: Self.insideKey)
                    // An arrival is a move from outside to inside; an unknown start (first launch, new home) is not.
                    if inside, was == false, Date() >= self.graceUntil {
                        await self.handleArrival()
                    }
                }
            } catch {
                // Monitoring ended. Nothing is logged: this path sits next to location.
            }
        }
    }

    private func disarm() {
        loop?.cancel()
        loop = nil
        if let m = monitor { Task { await m.remove(Self.monitorId) } }
    }

    // MARK: arrival

    private func handleArrival() async {
        guard settings.arrivalBriefOn, canMonitor else { return }
        let d = UserDefaults.standard
        let last = d.object(forKey: Self.lastKey) as? Double
        guard ArrivalRules.shouldBrief(last: last.map { Date(timeIntervalSince1970: $0) }, now: Date()) else { return }
        let n = await UNUserNotificationCenter.current().notificationSettings()
        guard n.authorizationStatus == .authorized || n.authorizationStatus == .provisional else { return }
        await Notify.schedule(title: "Alfred", body: "Welcome home, master. Shall we go over the evening?",
                              at: Date(), info: ["action": "arrival_brief"], id: Self.notifId)
        d.set(Date().timeIntervalSince1970, forKey: Self.lastKey)
    }
}
