import EventKit

/// Calendar and Reminders through one EventKit store. Permission is requested the first
/// time a request needs the data (or an action needs to write it).
@MainActor
final class EventKitProvider {
    let store = EKEventStore()

    // MARK: Permissions

    func calendarAccess() async -> Bool {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: return true
        case .notDetermined, .writeOnly: return (try? await store.requestFullAccessToEvents()) ?? false
        default: return false
        }
    }

    /// Writing an event only needs write access; full access also satisfies it.
    func calendarWriteAccess() async -> Bool {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess, .writeOnly: return true
        case .notDetermined: return (try? await store.requestWriteOnlyAccessToEvents()) ?? false
        default: return false
        }
    }

    func remindersAccess() async -> Bool {
        switch EKEventStore.authorizationStatus(for: .reminder) {
        case .fullAccess: return true
        case .notDetermined: return (try? await store.requestFullAccessToReminders()) ?? false
        default: return false
        }
    }

    // MARK: Reading

    /// Events today and tomorrow, or nil without permission.
    func events(now: Date, calendar: Calendar = .current) async -> [CalendarItem]? {
        guard await calendarAccess() else { return nil }
        let start = calendar.startOfDay(for: now)
        guard let end = calendar.date(byAdding: .day, value: 2, to: start) else { return nil }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: predicate).map {
            CalendarItem(title: $0.title ?? "", start: $0.startDate, end: $0.endDate,
                         isAllDay: $0.isAllDay, location: $0.location)
        }
    }

    /// Open (incomplete) reminders, or nil without permission.
    func openReminders() async -> [ReminderItem]? {
        guard await remindersAccess() else { return nil }
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        nonisolated(unsafe) let store = self.store
        nonisolated(unsafe) let query = predicate
        return await Self.fetch(store: store, predicate: query)
    }

    /// Built outside the main actor: EventKit calls back on its own queue.
    nonisolated private static func fetch(store: EKEventStore, predicate: NSPredicate) async -> [ReminderItem] {
        nonisolated(unsafe) let store = store
        return await withCheckedContinuation { (cont: CheckedContinuation<[ReminderItem], Never>) in
            store.fetchReminders(matching: predicate) { @Sendable reminders in
                let mapped = (reminders ?? []).map { reminder in
                    ReminderItem(title: reminder.title ?? "",
                                 due: reminder.dueDateComponents.flatMap { Calendar.current.date(from: $0) })
                }
                cont.resume(returning: mapped)
            }
        }
    }

    // MARK: Writing (only after the user confirms)

    func addReminder(title: String, due: Date?, notes: String?) async throws {
        guard await remindersAccess() else { throw EventKitError.denied("Reminders") }
        let reminder = EKReminder(eventStore: store)
        reminder.title = title
        reminder.notes = notes
        if let due {
            reminder.dueDateComponents = Calendar.current.dateComponents(
                [.year, .month, .day, .hour, .minute, .timeZone], from: due)
            reminder.addAlarm(EKAlarm(absoluteDate: due))
        }
        guard let list = store.defaultCalendarForNewReminders() else { throw EventKitError.noDefault }
        reminder.calendar = list
        try store.save(reminder, commit: true)
    }

    func addEvent(title: String, start: Date, end: Date, location: String?, notes: String?) async throws {
        guard await calendarWriteAccess() else { throw EventKitError.denied("Calendars") }
        let event = EKEvent(eventStore: store)
        event.title = title
        event.startDate = start
        event.endDate = end
        event.location = location
        event.notes = notes
        guard let calendar = store.defaultCalendarForNewEvents else { throw EventKitError.noDefault }
        event.calendar = calendar
        try store.save(event, span: .thisEvent, commit: true)
    }
}

enum EventKitError: LocalizedError {
    case denied(String)
    case noDefault

    var errorDescription: String? {
        switch self {
        case .denied(let what): "Mesh doesn't have access to \(what). You can allow it in Settings."
        case .noDefault: "There's no default list or calendar to add it to."
        }
    }
}
