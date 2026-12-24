import AppKit
import EventKit

/// The Mac's calendars, read to name a note after the meeting it records and to know who was
/// invited: the Calendar app's accounts, Google and Exchange included once they are added in
/// System Settings › Internet Accounts, so no Google sign-in of its own. Read only; the meeting's
/// title and people go to Claude with the transcript, nowhere else.
enum MeetingCalendar {
    /// Settings › Notes › "Name notes after calendar meetings"; on once access is given.
    static let key = "noteTakerCalendar"

    enum Access { case notAsked, granted, denied }

    private static let store = EKEventStore()

    static var access: Access {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .notDetermined: return .notAsked
        case .fullAccess: return .granted
        default: return .denied // denied, restricted, or write-only (which can't read events)
        }
    }

    static var isOn: Bool {
        access == .granted && (UserDefaults.standard.object(forKey: key) as? Bool ?? true)
    }

    /// Asks macOS for access; `done` gets whether it was given, on the main thread.
    static func connect(_ done: @escaping (Bool) -> Void) {
        store.requestFullAccessToEvents { granted, error in
            if let error { Log.write("calendar: asking for access failed: \(error.localizedDescription)") }
            Log.write("calendar: access \(granted ? "given" : "not given")")
            DispatchQueue.main.async { done(granted) }
        }
    }

    /// Privacy & Security › Calendars, where access refused once can be given after all.
    static func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!)
    }

    /// The meeting a recording from `start` to `end` belongs to (see `MeetingCandidate.best`):
    /// timed events that weren't cancelled or declined, on any calendar.
    static func meeting(from start: Date, to end: Date) -> NoteMeeting? {
        guard isOn else { return nil }
        let until = max(end, start.addingTimeInterval(MeetingCandidate<EKEvent>.lead))
        let events = store.events(matching: store.predicateForEvents(withStart: start, end: until, calendars: nil))
        let candidates = events.filter { !$0.isAllDay && $0.status != .canceled && !declined($0) }.map { event in
            MeetingCandidate(start: event.startDate, end: event.endDate,
                             isCall: !others(event).isEmpty || hasCallLink(event), value: event)
        }
        guard let event = MeetingCandidate.best(candidates, from: start, to: end) else { return nil }
        let title = (event.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let me = event.attendees?.first(where: \.isCurrentUser).flatMap { person(of: $0).name }
        return NoteMeeting(title: title, start: event.startDate, end: event.endDate, calendar: event.calendar?.title,
                           attendees: others(event).map(person), me: me)
    }

    private static func declined(_ event: EKEvent) -> Bool {
        event.attendees?.first(where: \.isCurrentUser)?.participantStatus == .declined
    }

    /// The people invited besides the user: no rooms or equipment, no one who declined.
    private static func others(_ event: EKEvent) -> [EKParticipant] {
        (event.attendees ?? []).filter {
            !$0.isCurrentUser && $0.participantType != .room && $0.participantType != .resource
                && $0.participantStatus != .declined
        }
    }

    private static func person(of participant: EKParticipant) -> NoteAttendee {
        let url = participant.url.absoluteString
        let email = url.lowercased().hasPrefix("mailto:") ? String(url.dropFirst("mailto:".count)).removingPercentEncoding : nil
        // Without a name, calendars put the email address in its place.
        let name = participant.name.flatMap { $0.contains("@") || $0.isEmpty ? nil : $0 }
        return NoteAttendee(name: name, email: email?.isEmpty == false ? email : nil)
    }

    private static let callHosts = ["meet.google.com", "zoom.us", "teams.microsoft.com", "teams.live.com",
                                    "webex.com", "whereby.com", "facetime.apple.com", "slack.com/huddle"]

    private static func hasCallLink(_ event: EKEvent) -> Bool {
        let text = [event.url?.absoluteString, event.location, event.notes].compactMap { $0 }.joined(separator: " ").lowercased()
        return callHosts.contains { text.contains($0) }
    }
}
