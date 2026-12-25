import Foundation
import UIKit
import CoreLocation
import Contacts
import EventKit
import UserNotifications
import Photos
import AVFoundation
import Network

// MARK: Location
final class LocationService: NSObject, CLLocationManagerDelegate {
    static let shared = LocationService()
    private let manager = CLLocationManager()
    private var waiters: [UUID: CheckedContinuation<CLLocation?, Never>] = [:]
    private var authWaiters: [UUID: CheckedContinuation<CLAuthorizationStatus, Never>] = [:]

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }
    func requestPermission() { manager.requestWhenInUseAuthorization() }
    func requestAlwaysPermission() { manager.requestAlwaysAuthorization() }
    var authorization: CLAuthorizationStatus { manager.authorizationStatus }

    /// A fresh, best-accuracy fix for choosing a place (never the cached kilometre-level one).
    /// Nil when location is off or unanswered yet; the caller still checks the accuracy.
    func preciseFix() async -> CLLocation? {
        let status = manager.authorizationStatus
        if status == .notDetermined { manager.requestWhenInUseAuthorization(); return nil }
        if status == .denied || status == .restricted { return nil }
        manager.desiredAccuracy = kCLLocationAccuracyBest
        let fix = await awaitFix(timeout: 15)
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
        return fix
    }

    func current() async -> CLLocation? {
        var status = manager.authorizationStatus
        if status == .notDetermined {
            // Wait for the owner to answer the permission prompt before asking for a fix; requesting one first fails.
            status = await awaitAuthorization(timeout: 20)
        }
        if status == .denied || status == .restricted || status == .notDetermined { return nil }
        guard status == .authorizedWhenInUse || status == .authorizedAlways else { return nil }
        if let l = manager.location, Date().timeIntervalSince(l.timestamp) < 600 { return l }
        return await awaitFix(timeout: 10)
    }
    /// Waits for the owner's answer to the permission prompt, or for a timeout to give up.
    private func awaitAuthorization(timeout: TimeInterval) async -> CLAuthorizationStatus {
        await withCheckedContinuation { cont in
            DispatchQueue.main.async {
                let status = self.manager.authorizationStatus
                if status != .notDetermined { cont.resume(returning: status); return }
                let id = UUID()
                self.authWaiters[id] = cont
                self.manager.requestWhenInUseAuthorization()
                DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                    self.authWaiters.removeValue(forKey: id)?.resume(returning: self.manager.authorizationStatus)
                }
            }
        }
    }
    /// One requestLocation round trip, resolved by the delegate or by its own timeout, never by that of an earlier one.
    private func awaitFix(timeout: TimeInterval) async -> CLLocation? {
        await withCheckedContinuation { cont in
            DispatchQueue.main.async {
                let id = UUID()
                self.waiters[id] = cont
                self.manager.requestLocation()
                DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { self.waiters.removeValue(forKey: id)?.resume(returning: nil) }
            }
        }
    }
    private func finish(_ l: CLLocation?) {
        let w = waiters; waiters = [:]
        w.values.forEach { $0.resume(returning: l) }
    }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        DispatchQueue.main.async { self.finish(locations.last) }
    }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        DispatchQueue.main.async { self.finish(nil) }
    }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        DispatchQueue.main.async {
            let status = manager.authorizationStatus
            if status != .notDetermined && !self.authWaiters.isEmpty {
                let waiting = self.authWaiters
                self.authWaiters = [:]
                waiting.values.forEach { $0.resume(returning: status) }
            }
            Task { @MainActor in ArrivalBriefManager.shared.authorizationChanged() }
        }
    }
    func label(for l: CLLocation) async -> String {
        guard let p = try? await CLGeocoder().reverseGeocodeLocation(l).first else { return "" }
        return [p.locality ?? p.subAdministrativeArea, p.administrativeArea, p.isoCountryCode].compactMap { $0 }.joined(separator: ", ")
    }
}

// MARK: Contacts
enum ContactsService {
    static func find(_ name: String) async -> String {
        let store = CNContactStore(), shows = await PhoneQuestion.canShow
        guard shows || CNContactStore.authorizationStatus(for: .contacts) != .notDetermined else { return PhoneQuestion.later }
        let granted = (try? await store.requestAccess(for: .contacts)) ?? false
        guard granted else { return "I can't access Contacts. Allow it in Settings › Apps › Alfred." }
        let q = name.lowercased().trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return "Need a name." }
        let keys = [CNContactGivenNameKey, CNContactMiddleNameKey, CNContactFamilyNameKey, CNContactNicknameKey,
                    CNContactOrganizationNameKey, CNContactPhoneNumbersKey, CNContactEmailAddressesKey] as [CNKeyDescriptor]
        var hits: [(Int, String)] = []
        try? store.enumerateContacts(with: CNContactFetchRequest(keysToFetch: keys)) { c, _ in
            let full = [c.givenName, c.middleName, c.familyName].filter { !$0.isEmpty }.joined(separator: " ")
            var s = 0
            for n in [full, c.nickname, c.organizationName, c.givenName].filter({ !$0.isEmpty }).map({ $0.lowercased() }) {
                if n == q { s = max(s, 3) }
                else if n.hasPrefix(q + " ") || q.hasPrefix(n + " ") { s = max(s, 2) }
                else if q.split(separator: " ").allSatisfy({ n.contains($0) }) { s = max(s, 1) }
            }
            guard s > 0 else { return }
            let phones = c.phoneNumbers.map { "\(CNLabeledValue<CNPhoneNumber>.localizedString(forLabel: $0.label ?? "phone")): \($0.value.stringValue)" }.joined(separator: ", ")
            let emails = c.emailAddresses.map { $0.value as String }.joined(separator: ", ")
            let who = full.isEmpty ? c.organizationName : full
            hits.append((s, "- \(who)\(c.nickname.isEmpty ? "" : " (\(c.nickname))"): \(phones.isEmpty ? "no phone" : phones)\(emails.isEmpty ? "" : "; email " + emails)"))
        }
        if hits.isEmpty { return "No contact matches \"\(name)\". If it's a relationship (mom, boss), check memory or ask the user for the name." }
        return hits.sorted { $0.0 > $1.0 }.prefix(5).map { $0.1 }.joined(separator: "\n")
    }
}

// MARK: Calendar & Reminders
enum CalendarService {
    static let store = EKEventStore()
    static func remindersOK() async -> Bool { await mayAsk(.reminder) ? (try? await store.requestFullAccessToReminders()) ?? false : false }
    static func eventsOK() async -> Bool { await mayAsk(.event) ? (try? await store.requestFullAccessToEvents()) ?? false : false }
    /// False while iOS has yet to ask and can't show its question now.
    static var status: (EKEntityType) -> EKAuthorizationStatus = { EKEventStore.authorizationStatus(for: $0) }
    private static func mayAsk(_ type: EKEntityType) async -> Bool {
        let shows = await PhoneQuestion.canShow
        return shows || status(type) != .notDetermined
    }
    static let noAccess = "I can't access that. Allow it in Settings › Apps › Alfred."

    static func addReminder(title: String, due: Date?, hasTime: Bool, notes: String?) async -> String {
        guard await remindersOK() else { return status(.reminder) == .notDetermined ? "Couldn't save it. " + PhoneQuestion.later : noAccess }
        let r = EKReminder(eventStore: store)
        r.title = title
        r.notes = notes
        r.calendar = store.defaultCalendarForNewReminders()
        if let d = due {
            let comps: Set<Calendar.Component> = hasTime ? [.year, .month, .day, .hour, .minute] : [.year, .month, .day]
            r.dueDateComponents = Calendar.current.dateComponents(comps, from: d)
            if hasTime { r.addAlarm(EKAlarm(absoluteDate: d)) }
        }
        do { try store.save(r, commit: true) } catch { return "Couldn't save the reminder: \(error.localizedDescription)" }
        await UndoStack.shared.made(.reminder, id: r.calendarItemIdentifier)
        let when = due.map { " for " + $0.formatted(date: .abbreviated, time: hasTime ? .shortened : .omitted) } ?? ""
        return "Reminder saved\(when)."
    }

    static func listReminders(all: Bool) async -> String {
        guard await remindersOK() else { return noAccess }
        let end = Calendar.current.date(bySettingHour: 23, minute: 59, second: 59, of: Date()) ?? Date()
        let pred = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: all ? nil : end, calendars: nil)
        let items: [EKReminder] = await withCheckedContinuation { cont in
            store.fetchReminders(matching: pred) { cont.resume(returning: $0 ?? []) }
        }
        if items.isEmpty { return all ? "No open reminders." : "Nothing due today or overdue." }
        return items.prefix(25).map { r -> String in
            let due = r.dueDateComponents.flatMap { Calendar.current.date(from: $0) }
            return "- \(r.title ?? "Untitled")" + (due.map { " (due \($0.formatted(date: .abbreviated, time: .shortened)))" } ?? "")
        }.joined(separator: "\n")
    }

    /// Whether this kind of data may be read. Asks only the first time: after "Don't Allow" it stays no.
    private static func canRead(_ type: EKEntityType) async -> Bool {
        switch EKEventStore.authorizationStatus(for: type) {
        case .fullAccess: return true
        case .notDetermined: return type == .event ? await eventsOK() : await remindersOK()
        default: return false
        }
    }

    /// The spoken agenda: events in the next 24 hours and reminders due by tonight, read on the phone only.
    static func agenda(now: Date = Date()) async -> String {
        let cal = Calendar.current
        let eventsAllowed = await canRead(.event)
        let remindersAllowed = await canRead(.reminder)
        guard eventsAllowed || remindersAllowed else { return AgendaBrief.noAccess }
        var events: [AgendaEvent] = []
        if eventsAllowed {
            let pred = store.predicateForEvents(withStart: now, end: now.addingTimeInterval(24 * 3600), calendars: nil)
            events = store.events(matching: pred).map { AgendaEvent(title: $0.title ?? "", start: $0.startDate, isAllDay: $0.isAllDay) }
        }
        var reminders: [AgendaReminder] = []
        if remindersAllowed {
            let endOfToday = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now)) ?? now
            let pred = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: endOfToday, calendars: nil)
            let items: [EKReminder] = await withCheckedContinuation { cont in
                store.fetchReminders(matching: pred) { cont.resume(returning: $0 ?? []) }
            }
            reminders = items.map { r in
                AgendaReminder(title: r.title ?? "", due: r.dueDateComponents.flatMap { cal.date(from: $0) })
            }
        }
        return AgendaBrief.compose(events: events, reminders: reminders, now: now, calendar: cal)
    }

    static func addEvent(title: String, start: Date, end: Date?, location: String?, notes: String?, allDay: Bool) async -> String {
        if let end, end < start { return "The end time is before the start time, so I didn't save it." }
        guard await eventsOK() else { return noAccess }
        let e = EKEvent(eventStore: store)
        e.title = title
        e.startDate = start
        e.endDate = end ?? start.addingTimeInterval(3600)
        e.isAllDay = allDay
        e.location = location
        e.notes = notes
        e.calendar = store.defaultCalendarForNewEvents
        do { try store.save(e, span: .thisEvent) } catch { return "Couldn't add the event: \(error.localizedDescription)" }
        await UndoStack.shared.made(.event, id: e.eventIdentifier ?? "")
        return "Added \"\(title)\" on \(start.formatted(date: .abbreviated, time: allDay ? .omitted : .shortened))."
    }

    static func listEvents(days: Int) async -> String {
        guard await eventsOK() else { return noAccess }
        let d = min(max(days, 1), 14)
        let start = Calendar.current.startOfDay(for: Date())
        let end = Calendar.current.date(byAdding: .day, value: d, to: start) ?? start
        let events = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil))
            .sorted { $0.startDate < $1.startDate }
        if events.isEmpty { return d == 1 ? "Nothing on the calendar today." : "Nothing in the next \(d) days." }
        return events.prefix(30).map { e -> String in
            let when = e.isAllDay ? e.startDate.formatted(date: .abbreviated, time: .omitted) + " (all day)"
                : e.startDate.formatted(date: .abbreviated, time: .shortened) + " to " + e.endDate.formatted(date: .omitted, time: .shortened)
            return "- \(when): \(e.title ?? "Event")" + ((e.location ?? "").isEmpty ? "" : " at \(e.location ?? "")")
        }.joined(separator: "\n")
    }
}

// MARK: Notifications (timers, alerts, tap-to-continue)
enum Notify {
    @discardableResult
    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }
    static func schedule(title: String, body: String, at date: Date, info: [String: String] = [:], id: String = UUID().uuidString) async {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        c.userInfo = info
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, date.timeIntervalSinceNow), repeats: false)
        await add(UNNotificationRequest(identifier: id, content: c, trigger: trigger))
    }
    static func daily(hour: Int, minute: Int = 0, id: String, title: String, body: String, info: [String: String]) async {
        cancel(id)
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        c.userInfo = info
        var comps = DateComponents(); comps.hour = hour; comps.minute = minute
        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)
        await add(UNNotificationRequest(identifier: id, content: c, trigger: trigger))
    }

    /// iOS makes the caller wait for its answer to these, and it can be slow; on the main thread Alfred would stand still.
    /// One queue, so a cancel and the notification that follows it keep their order.
    private static let queue = DispatchQueue(label: "alfred.notify", qos: .userInitiated)
    /// Swapped for a stand-in in tests.
    static var remove: (_ id: String, _ shownToo: Bool) -> Void = realRemove
    static let realRemove: (String, Bool) -> Void = { id, shownToo in
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [id])
        if shownToo { center.removeDeliveredNotifications(withIdentifiers: [id]) }
    }
    /// `shownToo`: also takes it off the lock screen.
    static func cancel(_ id: String, shownToo: Bool = false) {
        let remove = remove
        queue.async { remove(id, shownToo) }
    }
    private static func add(_ request: UNNotificationRequest) async {
        nonisolated(unsafe) let request = request   // only handed on
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async { UNUserNotificationCenter.current().add(request, withCompletionHandler: { _ in done.resume() }) }
        }
    }
}

// MARK: Screen: live frames from the "Alfred Screen" broadcast, or your latest screenshot
enum SharedScreen {
    /// The folder shared with Alfred Screen. It belongs to the install, so it is looked up once.
    static let folder = ShareFolder.find()
    static var container: URL? { folder?.url }
    private static let extensionURL = ShareFolder.broadcastExtension(in: Bundle.main.bundleURL)
    static var extensionID: String? { extensionURL.flatMap { Bundle(url: $0)?.bundleIdentifier } }

    /// For tests.
    @TaskLocal static var assumed: ShareState?
    @MainActor static var state: ShareState {
        if let assumed { return assumed }
        if extensionURL == nil { return .noExtension }
        guard let folder else { return .noFolder }
        return .of(folder.status, now: Date(), captured: UIScreen.main.isCaptured)
    }
    @MainActor static var isLive: Bool { state.isLive }

    /// Ends the share: Alfred Screen sees the note within about a second.
    @MainActor static func stop() {
        guard isLive || state == .starting || state == .noPicture else { return }
        folder?.write(Data(), .stop)
    }

    /// If iOS closed Alfred Screen before it could tidy up, its last picture goes now.
    static func tidy() {
        if let folder, ShareState.of(folder.status, now: Date(), captured: false) == .lost { folder.removePictures() }
    }

    // Alfred Screen can't tell which app it is looking at, so the app says when that is Alfred himself.
    static let launched = Date()
    private static let frontQueue = DispatchQueue(label: "alfred.in-front")
    private static var frontTimer: DispatchSourceTimer?

    /// Finished when it returns, so the mark is gone before iOS suspends the app.
    static func setInFront(_ on: Bool) {
        guard let folder else { return }
        frontQueue.sync {
            guard on == (frontTimer == nil) else { return }
            frontTimer?.cancel()
            frontTimer = nil
            guard on else { folder.remove(.front); return }
            // A launch takes a moment, and Alfred already covers the screen then.
            let now = Date(), since = now.timeIntervalSince(launched) < 5 ? launched : now
            let timer = DispatchSource.makeTimerSource(queue: frontQueue)
            timer.schedule(deadline: .now(), repeating: 1)
            timer.setEventHandler { folder.markFront(since: since) }
            frontTimer = timer
            timer.resume()
        }
    }

    /// Pass maxAge (seconds) to ignore old screenshots, so private old images are never sent automatically.
    static func latestScreenshot(maxAge: TimeInterval? = nil, mayAsk: Bool = true) async -> (image: UIImage, taken: Date?)? {
        // Away from Alfred iOS can't show its question about Photos, and waiting for the answer would hang.
        guard mayAsk || PHPhotoLibrary.authorizationStatus(for: .readWrite) != .notDetermined else { return nil }
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited,
              let album = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumScreenshots, options: nil).firstObject
        else { return nil }
        let opts = PHFetchOptions()
        opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        opts.fetchLimit = 1
        if let maxAge = maxAge {
            opts.predicate = NSPredicate(format: "creationDate > %@", Date().addingTimeInterval(-maxAge) as NSDate)
        }
        guard let asset = PHAsset.fetchAssets(in: album, options: opts).firstObject else { return nil }
        let image: UIImage? = await withCheckedContinuation { cont in
            let o = PHImageRequestOptions()
            o.deliveryMode = .highQualityFormat
            o.isNetworkAccessAllowed = true
            PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 1400, height: 1400),
                                                  contentMode: .aspectFit, options: o) { img, _ in cont.resume(returning: img) }
        }
        return image.map { ($0, asset.creationDate) }
    }
}

extension UIImage {
    /// Two screens in one picture: this one left of the other, or above it when they are wide.
    func beside(_ other: UIImage) -> UIImage {
        let wide = size.width > size.height
        let whole = wide ? CGSize(width: max(size.width, other.size.width), height: size.height + other.size.height)
                         : CGSize(width: size.width + other.size.width, height: max(size.height, other.size.height))
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
        return UIGraphicsImageRenderer(size: whole, format: fmt).image { _ in
            draw(at: .zero)
            other.draw(at: wide ? CGPoint(x: 0, y: size.height) : CGPoint(x: size.width, y: 0))
        }
    }
    /// Shrinks and JPEG-encodes an image for the AI.
    func jpegBase64(maxSide: CGFloat = 1280) -> String? {
        let scale = min(1, maxSide / max(size.width, size.height))
        let target = CGSize(width: max(1, size.width * scale), height: max(1, size.height * scale))
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
        let img = UIGraphicsImageRenderer(size: target, format: fmt).image { _ in draw(in: CGRect(origin: .zero, size: target)) }
        return img.jpegData(compressionQuality: 0.6)?.base64EncodedString()
    }
}

// MARK: Telemetry & device control
final class NetMonitor {
    static let shared = NetMonitor()
    private let monitor = NWPathMonitor()
    private(set) var status = "checking"
    init() {
        monitor.pathUpdateHandler = { [weak self] p in
            self?.status = p.status != .satisfied ? "offline" : p.usesInterfaceType(.wifi) ? "Wi-Fi" : p.usesInterfaceType(.cellular) ? "cellular" : "online"
            Task { @MainActor in OfflineBrain.shared.connectionChanged() }
        }
        monitor.start(queue: DispatchQueue(label: "jarvis.net"))
    }
}

@MainActor
enum Telemetry {
    static func batteryPercent() -> Int {
        let l = UIDevice.current.batteryLevel
        return l < 0 ? -1 : Int((l * 100).rounded())
    }
    static func charging() -> Bool { [.charging, .full].contains(UIDevice.current.batteryState) }
    static func memoryMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size) / 4
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }
    static func freeStorageGB() -> Double {
        let v = try? Files.root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return Double(v?.volumeAvailableCapacityForImportantUsage ?? 0) / 1_000_000_000
    }
    static func thermal() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "normal"
        case .fair: return "warm"
        case .serious: return "hot"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }
    static func summary() -> String {
        let b = batteryPercent()
        return "Battery \(b < 0 ? "unknown" : "\(b)%")\(charging() ? " (charging)" : ""), thermal \(thermal()), network \(NetMonitor.shared.status), free storage \(String(format: "%.1f", freeStorageGB())) GB, Alfred memory use \(Int(memoryMB())) MB, iOS \(UIDevice.current.systemVersion)."
    }
    static func setBrightness(_ v: Double) -> String {
        guard UIApplication.shared.applicationState == .active else { return "I can only change brightness while Alfred is open on screen." }
        UIScreen.main.brightness = CGFloat(min(max(v, 0), 1))
        return "Brightness set to \(Int(min(max(v, 0), 1) * 100))%."
    }
    static func torch(_ on: Bool) -> String {
        guard let dev = AVCaptureDevice.default(for: .video), dev.hasTorch else { return "No flashlight available." }
        do {
            try dev.lockForConfiguration()
            dev.torchMode = on ? .on : .off
            dev.unlockForConfiguration()
            return on ? "Flashlight on." : "Flashlight off."
        } catch { return "Couldn't control the flashlight." }
    }
}
