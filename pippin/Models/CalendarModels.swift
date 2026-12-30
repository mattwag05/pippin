import Foundation

public struct CalendarInfo: Codable, Sendable {
    public let id: String
    public let title: String
    public let type: String
    public let color: String
    public let account: String

    public init(id: String, title: String, type: String, color: String, account: String) {
        self.id = id
        self.title = title
        self.type = type
        self.color = color
        self.account = account
    }
}

extension CalendarEvent: EssentialRow {
    public static let essentialFields = ["id", "title", "startDate", "endDate", "isAllDay", "location", "calendarTitle", "recurrence"]

    /// An event id is its calendar's id, a colon and its own: four characters of
    /// the first part are enough to find it again (`CalendarBridge.fullEventIds`).
    public static func shortId(_ row: [String: Any]) -> String? {
        guard let id = row["id"] as? String, let calendar = row["calendarId"] as? String, calendar.count > 4,
              id.hasPrefix(calendar + ":") else { return nil }
        return "\(calendar.prefix(4))\(id.dropFirst(calendar.count))"
    }
}

public struct CalendarEvent: Codable, Sendable {
    public let id: String
    public let calendarId: String
    public let calendarTitle: String
    public let title: String
    public let startDate: String
    public let endDate: String
    public let isAllDay: Bool
    public let location: String?
    public let notes: String?
    public let url: String?
    public let attendees: [Attendee]?
    public let recurrence: String?
    public let status: String
    public let alerts: [CalendarAlert]?
    /// Whether the event belongs to a recurring series. Every occurrence of a
    /// series shares `id`, so edit/delete also need `occurrenceDate`.
    public let isRecurring: Bool?
    /// Recurring events only: this occurrence's start, the value
    /// `calendar edit/delete/show --occurrence` takes.
    public let occurrenceDate: String?
    public var isLocal: Bool?

    public init(
        id: String,
        calendarId: String,
        calendarTitle: String,
        title: String,
        startDate: String,
        endDate: String,
        isAllDay: Bool,
        location: String? = nil,
        notes: String? = nil,
        url: String? = nil,
        attendees: [Attendee]? = nil,
        recurrence: String? = nil,
        status: String = "none",
        alerts: [CalendarAlert]? = nil,
        isRecurring: Bool? = nil,
        occurrenceDate: String? = nil, isLocal: Bool? = nil
    ) {
        self.id = id
        self.calendarId = calendarId
        self.calendarTitle = calendarTitle
        self.title = title
        self.startDate = startDate
        self.endDate = endDate
        self.isAllDay = isAllDay
        self.location = location
        self.notes = notes
        self.url = url
        self.attendees = attendees
        self.recurrence = recurrence
        self.status = status
        self.alerts = alerts
        self.isRecurring = isRecurring
        self.occurrenceDate = occurrenceDate
        self.isLocal = isLocal
    }
}

/// One alert on a calendar event, in a form an agent can round-trip.
/// `type` is `relative`, `absolute` or `location`.
public struct CalendarAlert: Codable, Sendable {
    public let type: String
    /// `relative`: signed seconds from the event start; negative fires before,
    /// zero at the start, positive after. Absent for absolute alerts.
    public let offsetSeconds: Int?
    /// `absolute`: ISO 8601 date and time the alert fires.
    public let date: String?
    /// `location`: `enter` or `leave` the alarm's structured location.
    public let proximity: String?
    /// Human-readable summary for display only.
    public let display: String

    public init(
        type: String,
        offsetSeconds: Int? = nil,
        date: String? = nil,
        proximity: String? = nil,
        display: String
    ) {
        self.type = type
        self.offsetSeconds = offsetSeconds
        self.date = date
        self.proximity = proximity
        self.display = display
    }
}

public struct Attendee: Codable, Sendable {
    public let name: String?
    public let email: String?
    public let status: String

    public init(name: String?, email: String?, status: String) {
        self.name = name
        self.email = email
        self.status = status
    }
}

public struct CalendarConflict: Codable, Sendable {
    public let events: [CalendarEvent]
    public let overlapStart: String
    public let overlapEnd: String
    public let overlapMinutes: Int

    public init(events: [CalendarEvent], overlapStart: String, overlapEnd: String, overlapMinutes: Int) {
        self.events = events
        self.overlapStart = overlapStart
        self.overlapEnd = overlapEnd
        self.overlapMinutes = overlapMinutes
    }
}
