import CoreLocation
import EventKit
import Foundation
import MapKit

/// "When do I have to leave?": the owner's next appointment with a place, the travel time from Apple Maps, and ten
/// minutes to spare. No AI is asked; Apple Maps gets the place and where the iPhone is.
enum LeaveTime {
    enum Way: Equatable {
        case car, foot, transit
        var words: String { self == .car ? "by car" : self == .foot ? "on foot" : "by public transport" }
        var transport: MKDirectionsTransportType { self == .car ? .automobile : self == .foot ? .walking : .transit }
    }
    struct Visit: Equatable {
        var title: String
        var start: Date
        var place: String
        var latitude: Double?, longitude: Double?
        /// For a calendar entry the first line is the name or the street; the rest is town and country.
        var short: String { place.components(separatedBy: "\n")[0].trimmingCharacters(in: .whitespaces) }
    }
    enum Travel: Equatable { case seconds(TimeInterval), nowhere, noLocation, noAnswer }
    struct Answer: Equatable {
        var say: String
        /// What an alert's line adds, without the time to leave.
        var facts = ""
        /// nil when there is nothing to be told later.
        var leaveAt: Date?
    }

    static let spare: TimeInterval = 600
    /// A longer way is far more likely the wrong place than the right one.
    static let longest: TimeInterval = 6 * 3600
    static let none = "I see no appointment with a place in the next day, master. Put the place in Calendar and I can work it out."

    /// A link or a call has no way to it.
    static func isPlace(_ s: String) -> Bool {
        let t = s.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return !t.isEmpty && !t.contains("://") && t.range(of: "\\b(?:zoom|teams meeting|google meet|webex|facetime|skype|online|virtual|by phone|phone call|call)\\b", options: .regularExpression) == nil
    }

    /// The next one; with a name, the next that has all its words.
    static func pick(_ visits: [Visit], about: String?, now: Date) -> Visit? {
        func words(_ s: String) -> Set<String> { Set(s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)) }
        let asked = words(about ?? "").subtracting(["appointment", "meeting", "the", "my", "a", "an", "at", "with"])
        return visits.filter { $0.start > now && isPlace($0.place) && asked.isSubset(of: words($0.title + " " + $0.place)) }.min { $0.start < $1.start }
    }

    static func plan(_ visits: [Visit], about: String?, way: Way, now: Date = Date(), travel: (Visit, Way) async -> Travel = apple) async -> Answer {
        guard let v = pick(visits, about: about, now: now) else { return Answer(say: none) }
        let begins = "\(v.title) begins at \(clock(v.start))"
        switch await travel(v, way) {
        case .noLocation: return Answer(say: "I don't know where you are, master. Allow Location for Alfred in the iPhone's Settings. \(begins).")
        case .nowhere: return Answer(say: "Apple Maps doesn't find “\(v.short)”, master. \(begins).")
        case .noAnswer: return Answer(say: "I couldn't get the travel time from Apple Maps just now, master. \(begins).")
        case .seconds(let s) where s > longest: return Answer(say: "Apple Maps puts “\(v.short)” more than six hours away, so it may be the wrong place, master. \(begins).")
        case .seconds(let s):
            let facts = "\(begins), and it is about \(length(s)) \(way.words) to \(v.short)."
            let leave = Date(timeIntervalSince1970: (v.start.addingTimeInterval(-s - spare).timeIntervalSince1970 / 60).rounded(.down) * 60)
            if now.addingTimeInterval(s) > v.start { return Answer(say: "You will be late unless you hurry, master. \(facts)") }
            guard leave > now else { return Answer(say: "Leave now, master. \(facts)") }
            return Answer(say: "Leave by \(clock(leave)), master. \(facts) That gives you ten minutes to spare.", facts: facts, leaveAt: leave)
        }
    }

    static func clock(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }
    static func length(_ seconds: TimeInterval) -> String {
        let all = max(1, Int((seconds / 60).rounded(.up))), h = all / 60, m = all % 60
        let minutes = "\(m) minute\(m == 1 ? "" : "s")"
        return h == 0 ? minutes : "\(h) hour\(h == 1 ? "" : "s")" + (m == 0 ? "" : " and \(minutes)")
    }
    /// The local ISO date-time that set_alarm reads.
    static func stamp(_ d: Date, _ calendar: Calendar = Calendar(identifier: .gregorian)) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: d)
        return String(format: "%04d-%02d-%02dT%02d:%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0)
    }

    // MARK: the iPhone

    static func apple(_ v: Visit, _ way: Way) async -> Travel {
        guard let here = await LocationService.shared.current() else { return .noLocation }
        let from = here.coordinate, arrival = v.start, transport = way.transport, place = v.place.replacingOccurrences(of: "\n", with: ", ")
        let known = v.latitude.flatMap { a in v.longitude.map { CLLocationCoordinate2D(latitude: a, longitude: $0) } }
        let found = try? await withDeadline(seconds: 12) { () async throws -> Travel in
            let goal: MKMapItem
            if let known {
                goal = MKMapItem(placemark: MKPlacemark(coordinate: known))
            } else {
                let search = MKLocalSearch.Request()
                search.naturalLanguageQuery = place
                search.region = MKCoordinateRegion(center: from, latitudinalMeters: 50_000, longitudinalMeters: 50_000)
                do {
                    guard let first = try await MKLocalSearch(request: search).start().mapItems.first else { return .nowhere }
                    goal = first
                } catch let e as MKError where e.code == .placemarkNotFound { return .nowhere }
            }
            let request = MKDirections.Request()
            request.source = MKMapItem(placemark: MKPlacemark(coordinate: from))
            request.destination = goal
            request.transportType = transport
            request.arrivalDate = arrival
            return .seconds(try await MKDirections(request: request).calculateETA().expectedTravelTime)
        }
        return found ?? .noAnswer
    }
}

extension CalendarService {
    /// Appointments of the next 24 hours that name a place, read on the phone only. nil without access.
    static func visits(now: Date = Date()) async -> [LeaveTime.Visit]? {
        guard await eventsOK() else { return nil }
        let pred = store.predicateForEvents(withStart: now, end: now.addingTimeInterval(24 * 3600), calendars: nil)
        return store.events(matching: pred).filter { e in
            !e.isAllDay && e.status != .canceled && e.attendees?.first(where: \.isCurrentUser)?.participantStatus != .declined
        }.compactMap { e in
            guard let start = e.startDate, let place = e.location ?? e.structuredLocation?.title, LeaveTime.isPlace(place) else { return nil }
            let title = (e.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines), spot = e.structuredLocation?.geoLocation?.coordinate
            return LeaveTime.Visit(title: title.isEmpty ? "Your appointment" : String(title.prefix(80)), start: start, place: place,
                                   latitude: spot?.latitude, longitude: spot?.longitude)
        }
    }
}
