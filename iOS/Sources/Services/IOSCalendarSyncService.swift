import EventKit
import Foundation
import LabForgeCore

/// iOS 17+ EventKit bridge for **hard (fixed-time) events only**.
///
/// Reads today's and the next 7 days' appointments so focus gaps can be computed between them, and —
/// only on an explicit user action — creates, edits or deletes a single hard event. Never writes
/// to-do tasks, never touches read-only / subscribed calendars. All `EKEvent` / `EKCalendar` objects
/// stay on the main actor; only `Sendable` snapshots (`HardEvent`, `SystemCalendarInfo`) leave it.
@MainActor
final class IOSCalendarSyncService {

    enum AccessStatus: Equatable, Sendable {
        case notDetermined
        case authorized
        case denied
        case restricted
        case writeOnly
        case error(String)

        var description: String {
            switch self {
            case .notDetermined: return "尚未授权。开启后 iOS 会请求日历访问权限。"
            case .authorized: return "已授权：读取今日与近 7 天的固定日程，计算专注空档。"
            case .denied: return "日历权限已被拒绝。请前往「设置 → LabForge → 日历」改为「完全访问」。"
            case .restricted: return "日历访问受到限制（屏幕使用时间或设备管理）。"
            case .writeOnly: return "当前仅有「仅添加事件」权限，无法读取日程。请在「设置 → LabForge → 日历」改为「完全访问」。"
            case .error(let message): return "日历授权失败：\(message)"
            }
        }
    }

    struct SystemCalendarInfo: Identifiable, Hashable, Sendable {
        let id: String
        let title: String
        let sourceTitle: String
        let isSubscribed: Bool
        let allowsContentModifications: Bool
        let isDefaultForNewEvents: Bool
    }

    enum CalendarWriteError: LocalizedError, Equatable, Sendable {
        case unauthorized
        case noWritableCalendar
        case readOnlyCalendar(String)
        case eventNotFound
        case emptyTitle
        case invalidRange
        case saveFailed(String)

        var errorDescription: String? {
            switch self {
            case .unauthorized: return "还没有日历完全访问权限，请先在设置中授权。"
            case .noWritableCalendar: return "没有可写入的日历。请在系统「日历」App 中创建一个本地或 iCloud 日历。"
            case .readOnlyCalendar(let title): return "日历「\(title)」是只读的，无法修改其中的日程。"
            case .eventNotFound: return "在系统日历中找不到这条日程，可能已被删除或移动。"
            case .emptyTitle: return "请填写日程标题。"
            case .invalidRange: return "结束时间必须晚于开始时间。"
            case .saveFailed(let message): return "写入系统日历失败：\(message)"
            }
        }
    }

    private lazy var store = EKEventStore()

    // MARK: Authorization

    func currentStatus() -> AccessStatus {
        Self.map(EKEventStore.authorizationStatus(for: .event))
    }

    /// Requests full (read + write) access via the iOS 17 `requestFullAccessToEvents` API.
    func requestAccess() async -> AccessStatus {
        switch currentStatus() {
        case .authorized, .denied, .restricted:
            return currentStatus()
        default:
            break
        }
        let store = self.store
        do {
            let granted: Bool = try await withCheckedThrowingContinuation { continuation in
                Self.requestFullAccess(on: store) { granted, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(returning: granted)
                    }
                }
            }
            if granted {
                store.reset()
                return .authorized
            }
            let status = currentStatus()
            return status == .notDetermined ? .denied : status
        } catch {
            return .error(error.localizedDescription)
        }
    }

    /// Nonisolated so EventKit's background-queue completion is never treated as main-actor isolated.
    private nonisolated static func requestFullAccess(
        on store: EKEventStore,
        completion: @escaping @Sendable (Bool, (any Error)?) -> Void
    ) {
        store.requestFullAccessToEvents { granted, error in
            completion(granted, error)
        }
    }

    // MARK: Queries

    func fetchCalendars() -> [SystemCalendarInfo] {
        guard currentStatus() == .authorized else { return [] }
        let defaultID = store.defaultCalendarForNewEvents?.calendarIdentifier
        return store.calendars(for: .event)
            .map { calendar in
                SystemCalendarInfo(
                    id: calendar.calendarIdentifier,
                    title: calendar.title,
                    sourceTitle: calendar.source?.title ?? "",
                    isSubscribed: Self.isSubscribed(calendar),
                    allowsContentModifications: calendar.allowsContentModifications,
                    isDefaultForNewEvents: calendar.calendarIdentifier == defaultID)
            }
            .sorted { lhs, rhs in
                if lhs.isSubscribed != rhs.isSubscribed { return !lhs.isSubscribed }
                let source = lhs.sourceTitle.localizedStandardCompare(rhs.sourceTitle)
                if source != .orderedSame { return source == .orderedAscending }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
    }

    /// Hard events overlapping `[start of day, start of day + days)`.
    ///
    /// `calendarIDs` empty → every user-owned calendar (subscribed / birthday calendars excluded).
    func fetchEvents(from day: Date, days: Int, calendarIDs: [String], calendar: Calendar = .current) -> [HardEvent] {
        guard days > 0, currentStatus() == .authorized else { return [] }
        let start = calendar.startOfDay(for: day)
        guard let end = calendar.date(byAdding: .day, value: days, to: start) else { return [] }
        let all = store.calendars(for: .event)
        let selected: [EKCalendar]
        if calendarIDs.isEmpty {
            selected = all.filter { !Self.isSubscribed($0) }
        } else {
            let ids = Set(calendarIDs)
            selected = all.filter { ids.contains($0.calendarIdentifier) }
        }
        // An empty `calendars:` array would mean "all calendars" to EventKit — never pass one.
        guard !selected.isEmpty else { return [] }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: selected)
        return store.events(matching: predicate)
            .compactMap { event -> HardEvent? in
                guard event.status != .canceled, let s = event.startDate, let e = event.endDate,
                      e > start, s < end else { return nil }
                return Self.hardEvent(from: event)
            }
            .sorted { ($0.startTime, $0.id) < ($1.startTime, $1.id) }
    }

    // MARK: Writes (explicit user actions)

    /// Calendar used for new events: the preferred one when writable, else the system default, else the first writable.
    func resolveWriteCalendar(preferredID: String) -> EKCalendar? {
        guard currentStatus() == .authorized else { return nil }
        if !preferredID.isEmpty, let c = store.calendar(withIdentifier: preferredID), c.allowsContentModifications {
            return c
        }
        if let c = store.defaultCalendarForNewEvents, c.allowsContentModifications { return c }
        return store.calendars(for: .event).first { $0.allowsContentModifications && !Self.isSubscribed($0) }
    }

    func createEvent(title: String, location: String, start: Date, end: Date, isAllDay: Bool,
                     preferredCalendarID: String) throws -> HardEvent {
        guard currentStatus() == .authorized else { throw CalendarWriteError.unauthorized }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CalendarWriteError.emptyTitle }
        guard isAllDay || end > start else { throw CalendarWriteError.invalidRange }
        guard let target = resolveWriteCalendar(preferredID: preferredCalendarID) else {
            throw CalendarWriteError.noWritableCalendar
        }
        let event = EKEvent(eventStore: store)
        event.calendar = target
        event.title = trimmed
        let place = location.trimmingCharacters(in: .whitespacesAndNewlines)
        event.location = place.isEmpty ? nil : place
        apply(start: start, end: end, isAllDay: isAllDay, to: event)
        try save(event)
        return Self.hardEvent(from: event)
    }

    /// Updates a single occurrence (`.thisEvent`) of an editable system event.
    func updateEvent(_ original: HardEvent, title: String, location: String, start: Date, end: Date,
                     isAllDay: Bool) throws -> HardEvent {
        guard currentStatus() == .authorized else { throw CalendarWriteError.unauthorized }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CalendarWriteError.emptyTitle }
        guard isAllDay || end > start else { throw CalendarWriteError.invalidRange }
        let event = try locate(original)
        guard event.calendar?.allowsContentModifications == true else {
            throw CalendarWriteError.readOnlyCalendar(event.calendar?.title ?? original.calendarTitle)
        }
        event.title = trimmed
        let place = location.trimmingCharacters(in: .whitespacesAndNewlines)
        if place != (event.location ?? "") { event.location = place.isEmpty ? nil : place }
        apply(start: start, end: end, isAllDay: isAllDay, to: event)
        try save(event)
        return Self.hardEvent(from: event)
    }

    func deleteEvent(_ original: HardEvent) throws {
        guard currentStatus() == .authorized else { throw CalendarWriteError.unauthorized }
        let event = try locate(original)
        guard event.calendar?.allowsContentModifications == true else {
            throw CalendarWriteError.readOnlyCalendar(event.calendar?.title ?? original.calendarTitle)
        }
        do {
            try store.remove(event, span: .thisEvent, commit: true)
        } catch {
            store.reset()
            throw CalendarWriteError.saveFailed(error.localizedDescription)
        }
    }

    // MARK: Private

    private func locate(_ original: HardEvent) throws -> EKEvent {
        let identifier = original.externalEventID
        guard !identifier.isEmpty else { throw CalendarWriteError.eventNotFound }
        let occurrence = original.occurrenceStartTime ?? original.startTime
        // Recurring series: find the exact occurrence by date window.
        if original.isRecurring {
            let windowStart = occurrence.addingTimeInterval(-36 * 3600)
            let windowEnd = occurrence.addingTimeInterval(36 * 3600)
            let calendars = store.calendar(withIdentifier: original.calendarID).map { [$0] }
            let predicate = store.predicateForEvents(withStart: windowStart, end: windowEnd, calendars: calendars)
            let matches = store.events(matching: predicate).filter {
                ($0.eventIdentifier ?? $0.calendarItemIdentifier) == identifier
            }
            if let exact = matches.first(where: { abs(($0.occurrenceDate ?? $0.startDate).timeIntervalSince(occurrence)) < 1 }) {
                return exact
            }
            if let first = matches.min(by: {
                abs(($0.occurrenceDate ?? $0.startDate).timeIntervalSince(occurrence))
                    < abs(($1.occurrenceDate ?? $1.startDate).timeIntervalSince(occurrence))
            }) {
                return first
            }
            throw CalendarWriteError.eventNotFound
        }
        guard let event = store.event(withIdentifier: identifier) else { throw CalendarWriteError.eventNotFound }
        return event
    }

    private func apply(start: Date, end: Date, isAllDay: Bool, to event: EKEvent, calendar: Calendar = .current) {
        if isAllDay {
            let range = CalendarGapEngine.validatedAllDayRange(start: start, end: end, calendar: calendar)
                ?? CalendarGapEngine.InclusiveDayRange(startDay: calendar.startOfDay(for: start),
                                                       endDay: calendar.startOfDay(for: start))
            let bounds = CalendarGapEngine.eventKitAllDayBounds(for: range, calendar: calendar)
            event.isAllDay = true
            event.startDate = bounds.start
            event.endDate = bounds.end
        } else {
            event.isAllDay = false
            event.startDate = start
            event.endDate = max(end, start.addingTimeInterval(60))
        }
    }

    private func save(_ event: EKEvent) throws {
        do {
            try store.save(event, span: .thisEvent, commit: true)
        } catch {
            store.reset()
            let nsError = error as NSError
            if nsError.domain == EKErrorDomain, let code = EKError.Code(rawValue: nsError.code) {
                switch code {
                case .calendarReadOnly, .calendarIsImmutable, .calendarDoesNotAllowEvents, .sourceDoesNotAllowEvents:
                    throw CalendarWriteError.readOnlyCalendar(event.calendar?.title ?? "")
                case .eventStoreNotAuthorized:
                    throw CalendarWriteError.unauthorized
                default:
                    break
                }
            }
            throw CalendarWriteError.saveFailed(error.localizedDescription)
        }
    }

    static func hardEvent(from event: EKEvent) -> HardEvent {
        let start: Date = event.startDate ?? Date()
        let end: Date = event.endDate ?? start
        let occurrence: Date? = event.occurrenceDate
        let identifier = event.eventIdentifier ?? event.calendarItemIdentifier
        return HardEvent(
            id: "\(identifier)-\(Int((occurrence ?? start).timeIntervalSince1970))",
            title: event.title ?? "",
            startTime: start,
            endTime: max(start, end),
            isAllDay: event.isAllDay,
            location: event.location ?? "",
            calendarTitle: event.calendar?.title ?? "",
            source: .systemCalendar,
            externalEventID: identifier,
            calendarID: event.calendar?.calendarIdentifier ?? "",
            isReadOnly: !(event.calendar?.allowsContentModifications ?? false),
            isRecurring: event.hasRecurrenceRules || event.isDetached,
            isDetached: event.isDetached,
            occurrenceStartTime: occurrence)
    }

    private static func isSubscribed(_ calendar: EKCalendar) -> Bool {
        calendar.isSubscribed || calendar.type == .subscription || calendar.type == .birthday
    }

    private static func map(_ status: EKAuthorizationStatus) -> AccessStatus {
        switch status {
        case .notDetermined: return .notDetermined
        case .fullAccess: return .authorized
        case .writeOnly: return .writeOnly
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .notDetermined
        }
    }
}
