// Native macOS EventKit lookup to match a recorded meeting to its calendar event.
import EventKit
import Foundation

@MainActor
final class CalendarHelper {
    static let shared = CalendarHelper()
    private let store = EKEventStore()

    var isAuthorized: Bool {
        EKEventStore.authorizationStatus(for: .event) == .fullAccess
    }

    func requestAccess() async -> Bool {
        if isAuthorized { return true }
        do {
            return try await store.requestFullAccessToEvents()
        } catch {
            return false
        }
    }

    /// Finds the best overlapping non-all-day calendar event for a meeting's start time and duration.
    func matchingEvent(startedAt: Date, durationSec: Int?) -> CalendarEventInfo? {
        guard isAuthorized else { return nil }
        let dur = TimeInterval(max(durationSec ?? 1800, 300))
        let meetingEnd = startedAt.addingTimeInterval(dur)
        let searchStart = startedAt.addingTimeInterval(-15 * 60)
        let searchEnd = meetingEnd.addingTimeInterval(15 * 60)

        let predicate = store.predicateForEvents(withStart: searchStart, end: searchEnd, calendars: nil)
        let candidates = store.events(matching: predicate).filter { !$0.isAllDay }
        guard !candidates.isEmpty else { return nil }

        // Prefer the event with the largest overlap with the recording; tie-break by closest start time.
        let scored: [(EKEvent, TimeInterval, TimeInterval)] = candidates.compactMap { ev in
            guard let evStart = ev.startDate, let evEnd = ev.endDate else { return nil }
            let overlapStart = max(startedAt, evStart)
            let overlapEnd = min(meetingEnd, evEnd)
            let overlap = max(0, overlapEnd.timeIntervalSince(overlapStart))
            let startDiff = abs(evStart.timeIntervalSince(startedAt))
            guard overlap > 0 || startDiff <= 15 * 60 else { return nil }
            return (ev, overlap, startDiff)
        }
        guard let best = scored.max(by: { a, b in
            if a.1 != b.1 { return a.1 < b.1 }
            return a.2 > b.2
        })?.0 else { return nil }

        var seen = Set<String>()
        var attendees: [CalendarAttendeeInfo] = []
        func appendParticipant(_ p: EKParticipant?) {
            guard let p else { return }
            let rawURL = p.url.absoluteString
            let email: String
            if rawURL.lowercased().hasPrefix("mailto:") {
                email = String(rawURL.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                email = ""
            }
            let name = (p.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let key = (email.isEmpty ? name : email).lowercased()
            guard !key.isEmpty, seen.insert(key).inserted else { return }
            attendees.append(CalendarAttendeeInfo(name: name, email: email))
        }

        appendParticipant(best.organizer)
        for att in best.attendees ?? [] {
            appendParticipant(att)
        }

        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"

        return CalendarEventInfo(
            title: best.title ?? "",
            calendarName: best.calendar?.title ?? "",
            start: best.startDate.map { fmt.string(from: $0) },
            end: best.endDate.map { fmt.string(from: $0) },
            attendees: attendees
        )
    }
}
