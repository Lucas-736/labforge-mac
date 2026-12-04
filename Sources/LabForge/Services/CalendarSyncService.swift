import EventKit
import Foundation
import LabForgeCore

/// Bidirectional bridge to the macOS system calendar (EventKit) for **hard (fixed-time) events only**.
///
/// LabForge reads today's fixed appointments so focus gaps can be computed between them, and — only
/// on an explicit user action — creates, edits or deletes a single hard event (or a chosen span of a
/// recurring series). It never writes to-do tasks to the calendar, never touches read-only/subscribed
/// calendars, patches only user-modified fields so EventKit metadata (like structured locations) and
/// non-conflicting external edits survive, and keeps all data local to this Mac.
///
/// Crash safety: `requestFullAccessToEvents` makes TCC abort the process (SIGABRT) when the
/// `NSCalendarsFullAccessUsageDescription` key is missing from `Info.plist` — which is always the
/// case for a bare `swift run` executable. Every EventKit access therefore goes through
/// `isAvailable`, and the `EKEventStore` itself is only created once that check passes.
@MainActor
final class CalendarSyncService {

    enum AccessStatus: Equatable, Sendable {
        case unavailable
        case notDetermined
        case authorized
        case denied
        case restricted
        /// macOS 14+ write-only grant: events cannot be read.
        case writeOnly
        case error(String)
    }

    struct SystemCalendarInfo: Identifiable, Hashable, Sendable {
        let id: String
        let title: String
        let sourceTitle: String
        let isSubscribed: Bool
        /// `EKCalendar.allowsContentModifications`.
        let allowsContentModifications: Bool
        /// Matches `EKEventStore.defaultCalendarForNewEvents`.
        let isDefaultForNewEvents: Bool
    }

    struct SystemCalendarEvent: Identifiable, Hashable, Sendable {
        /// Stable per occurrence: `"<eventIdentifier>-<occurrenceDate epoch seconds>"`.
        let id: String
        let title: String
        let startTime: Date
        let endTime: Date
        let isAllDay: Bool
        let location: String
        let calendarID: String
        let calendarTitle: String
        /// Raw `eventIdentifier` (falls back to `calendarItemIdentifier`).
        let externalEventID: String
        /// The event's calendar does not allow modifications.
        let isReadOnly: Bool
        /// `true` when the event has recurrence rules OR is a detached exception of a recurring series.
        let isRecurring: Bool
        /// `EKEvent.isDetached` — detached single-occurrence exception of a recurring series.
        let isDetached: Bool
        /// Canonical `EKEvent.occurrenceDate` (`nil` if absent on a series/detached item).
        let occurrenceDate: Date?
    }

    /// Which occurrences of a recurring event an edit / delete applies to.
    enum RecurrenceEditSpan: String, CaseIterable, Identifiable, Sendable {
        case thisEvent
        case futureEvents

        var id: String { rawValue }

        var title: String {
            switch self {
            case .thisEvent: return "仅这一次"
            case .futureEvents: return "本次及以后"
            }
        }

        var ekSpan: EKSpan {
            switch self {
            case .thisEvent: return .thisEvent
            case .futureEvents: return .futureEvents
            }
        }
    }

    /// Explicit write destination: `.explicit` never silently falls back to another calendar.
    enum WriteTarget: Equatable, Sendable {
        case automatic(preferredID: String?, selectedIDs: [String])
        case explicit(calendarID: String, calendarTitle: String)
    }

    /// Normalized schedule payload — keeps all-day inclusive days strictly independent of hidden times.
    enum ScheduleInput: Equatable, Sendable {
        case allDay(CalendarGapEngine.InclusiveDayRange)
        case timed(start: Date, end: Date)
    }

    /// Snapshot of the event the user started editing or confirming for deletion.
    struct EventOrigin: Equatable, Sendable {
        let externalEventID: String
        let occurrenceDate: Date?
        let title: String
        let location: String
        let isAllDay: Bool
        let startTime: Date
        let endTime: Date
        let calendarID: String
        let isRecurring: Bool
        let isDetached: Bool

        init(from event: HardEvent) {
            self.externalEventID = event.externalEventID
            self.occurrenceDate = event.occurrenceStartTime
            self.title = event.title
            self.location = event.location
            self.isAllDay = event.isAllDay
            self.startTime = event.startTime
            self.endTime = event.endTime
            self.calendarID = event.calendarID
            self.isRecurring = event.isRecurring
            self.isDetached = event.isDetached
        }
    }

    enum CalendarWriteError: LocalizedError, Equatable, Sendable {
        case unavailable
        case unauthorized
        case noWritableCalendar
        case targetCalendarUnavailable(String)
        case readOnlyCalendar(String)
        case eventNotFound
        case staleEvent(SystemCalendarEvent)
        case externalConflict(SystemCalendarEvent)
        case eventNotMutable
        case invitesCannotBeMoved
        case detachedCannotApplyFutureSpan
        case cannotMoveRecurringEvent
        case emptyTitle
        case invalidRange
        case saveFailed(String)

        var errorDescription: String? {
            switch self {
            case .unavailable:
                return "当前无法访问系统日历（请通过 /Applications/LabForge.app 启动）。"
            case .unauthorized:
                return "尚未获得日历完全访问权限，请在「系统设置 → 隐私与安全性 → 日历」中允许 LabForge。"
            case .noWritableCalendar:
                return "没有可写入的 Apple 日历，请先在「日历」App 中创建一个本地或 iCloud 日历，或改为仅保存在 LabForge。"
            case .targetCalendarUnavailable(let title):
                let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
                return name.isEmpty
                    ? "你选择的 Apple 日历已不可用或被删除，草稿已保留，请重新选择保存位置。"
                    : "已选日历「\(name)」已不可用或已变为只读，草稿已保留，请重新选择保存位置。"
            case .readOnlyCalendar(let title):
                let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
                return name.isEmpty ? "该日历为只读或订阅日历，无法修改。" : "日历「\(name)」为只读或订阅日历，无法修改。"
            case .eventNotFound:
                return "在 Apple 日历中找不到这条日程，可能已被删除或移动到其他日期。"
            case .staleEvent:
                return "这条日程刚才在 Apple 日历里被改动过，已刷新为最新内容，请核对后再操作。"
            case .externalConflict:
                return "这条日程刚才在 Apple 日历里被修改过，且与你的改动有冲突。草稿已保留，你可以先载入最新内容，或再次点击以你的修改覆盖。"
            case .eventNotMutable:
                return "这条日程在 Apple 日历中受保护（例如受邀会议或服务端只读），无法直接修改或删除。"
            case .invitesCannotBeMoved:
                return "受邀会议不能移动到其他日历，请保留原日历后再试。"
            case .detachedCannotApplyFutureSpan:
                return "这是重复日程中被单独调整过的场次，只能修改或删除「仅这一次」。"
            case .cannotMoveRecurringEvent:
                return "重复日程暂不支持在此直接跨日历移动。"
            case .emptyTitle:
                return "请先写下日程名称。"
            case .invalidRange:
                return "结束时间不能早于开始时间。"
            case .saveFailed(let message):
                return "同步到 Apple 日历失败：\(message)"
            }
        }
    }

    static let usageDescriptionKey = "NSCalendarsFullAccessUsageDescription"

    /// `true` only inside a real `.app` bundle that declares the calendar usage description.
    static var isAvailable: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
            && Bundle.main.bundleIdentifier != nil
            && Bundle.main.object(forInfoDictionaryKey: usageDescriptionKey) != nil
    }

    private var eventStore: EKEventStore?
    private var changeObserver: (any NSObjectProtocol)?

    private var store: EKEventStore? {
        guard Self.isAvailable else { return nil }
        if let eventStore { return eventStore }
        let created = EKEventStore()
        eventStore = created
        return created
    }

    // MARK: - Authorization

    func currentStatus() -> AccessStatus {
        guard Self.isAvailable else { return .unavailable }
        return Self.map(EKEventStore.authorizationStatus(for: .event))
    }

    /// Kept for source compatibility; delegates to `requestAccess()`.
    func requestReadAccess() async -> AccessStatus { await requestAccess() }

    /// Requests full (read + write) access via `requestFullAccessToEvents`.
    func requestAccess() async -> AccessStatus {
        guard let store else { return .unavailable }
        switch currentStatus() {
        case .authorized, .denied, .restricted:
            return currentStatus()
        default:
            break
        }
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
            if granted { return .authorized }
            let status = currentStatus()
            return status == .notDetermined ? .denied : status
        } catch {
            return .error(error.localizedDescription)
        }
    }

    // MARK: - Queries

    /// Event calendars, non-subscribed first, then by source title, then by title.
    func fetchCalendars() -> [SystemCalendarInfo] {
        guard currentStatus() == .authorized, let store else { return [] }
        let defaultID = store.defaultCalendarForNewEvents?.calendarIdentifier
        return store.calendars(for: .event)
            .map { calendar in
                SystemCalendarInfo(
                    id: calendar.calendarIdentifier,
                    title: calendar.title,
                    sourceTitle: calendar.source?.title ?? "",
                    isSubscribed: Self.isSubscribed(calendar),
                    allowsContentModifications: calendar.allowsContentModifications,
                    isDefaultForNewEvents: calendar.calendarIdentifier == defaultID
                )
            }
            .sorted { lhs, rhs in
                if lhs.isSubscribed != rhs.isSubscribed { return !lhs.isSubscribed }
                let source = lhs.sourceTitle.localizedStandardCompare(rhs.sourceTitle)
                if source != .orderedSame { return source == .orderedAscending }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
    }

    /// Events overlapping `[dayStart, nextDayStart)`, sorted by start time.
    ///
    /// `calendarIDs == nil` or empty → all user-owned calendars (subscribed and birthday calendars
    /// excluded), so the feature works out of the box. Cancelled events are skipped.
    func fetchEvents(for day: Date, calendarIDs: Set<String>?, calendar: Calendar = .current) -> [SystemCalendarEvent] {
        guard currentStatus() == .authorized, let store else { return [] }
        let dayStart = calendar.startOfDay(for: day)
        guard let nextDayStart = calendar.date(byAdding: .day, value: 1, to: dayStart) else { return [] }

        let allCalendars = store.calendars(for: .event)
        let selected: [EKCalendar]
        if let calendarIDs, !calendarIDs.isEmpty {
            selected = allCalendars.filter { calendarIDs.contains($0.calendarIdentifier) }
        } else {
            selected = allCalendars.filter { !Self.isSubscribed($0) }
        }
        // An empty `calendars:` array would mean "all calendars" to EventKit — never pass one.
        guard !selected.isEmpty else { return [] }

        let predicate = store.predicateForEvents(withStart: dayStart, end: nextDayStart, calendars: selected)
        return store.events(matching: predicate)
            .compactMap { event -> SystemCalendarEvent? in
                guard event.status != .canceled,
                      let start = event.startDate, let end = event.endDate,
                      end > dayStart, start < nextDayStart else { return nil }
                return Self.snapshot(of: event)
            }
            .sorted { lhs, rhs in
                lhs.startTime != rhs.startTime ? lhs.startTime < rhs.startTime : lhs.id < rhs.id
            }
    }

    /// Events overlapping the `days` calendar days after `day` (`[nextDayStart, endDayStart)`), using one
    /// EventKit predicate and DST-safe day bounds. Same calendar filter and cancelled-event skipping as `fetchEvents(for:)`.
    func fetchUpcomingEvents(after day: Date, days: Int = 7, calendarIDs: Set<String>?,
                             calendar: Calendar = .current) -> [SystemCalendarEvent] {
        guard days > 0, currentStatus() == .authorized, let store else { return [] }
        let (_, nextDayStart) = CalendarGapEngine.dayBounds(for: day, calendar: calendar)
        var cursor = nextDayStart
        for _ in 0..<days {
            cursor = CalendarGapEngine.dayBounds(for: cursor, calendar: calendar).1
        }
        let endDayStart = cursor
        guard endDayStart > nextDayStart else { return [] }

        let allCalendars = store.calendars(for: .event)
        let selected: [EKCalendar]
        if let calendarIDs, !calendarIDs.isEmpty {
            selected = allCalendars.filter { calendarIDs.contains($0.calendarIdentifier) }
        } else {
            selected = allCalendars.filter { !Self.isSubscribed($0) }
        }
        guard !selected.isEmpty else { return [] }

        let predicate = store.predicateForEvents(withStart: nextDayStart, end: endDayStart, calendars: selected)
        return store.events(matching: predicate)
            .compactMap { event -> SystemCalendarEvent? in
                guard event.status != .canceled,
                      let start = event.startDate, let end = event.endDate else { return nil }
                let overlaps = end <= start
                    ? (start >= nextDayStart && start < endDayStart)
                    : (end > nextDayStart && start < endDayStart)
                guard overlaps else { return nil }
                return Self.snapshot(of: event)
            }
            .sorted { lhs, rhs in
                lhs.startTime != rhs.startTime ? lhs.startTime < rhs.startTime : lhs.id < rhs.id
            }
    }

    // MARK: - Pure write-calendar resolution (usable on cached lists without querying EventKit)

    /// Resolves the automatic write target purely from a pre-fetched list of calendars.
    ///
    /// Priority: a writable `preferredID` → (when `selectedIDs` is non-empty) the system default if it
    /// is selected, else the first selected writable calendar → the writable system default → the first
    /// writable calendar (non-subscribed first).
    static func resolveWriteCalendar(from calendars: [SystemCalendarInfo],
                                     preferredID: String?,
                                     selectedIDs: [String]) -> SystemCalendarInfo? {
        let writable = calendars.filter(\.allowsContentModifications)
        guard !writable.isEmpty else { return nil }
        if let preferred = preferredID?.trimmingCharacters(in: .whitespacesAndNewlines), !preferred.isEmpty,
           let match = writable.first(where: { $0.id == preferred }) {
            return match
        }
        let systemDefault = writable.first(where: \.isDefaultForNewEvents)
        if !selectedIDs.isEmpty {
            let selected = Set(selectedIDs)
            if let systemDefault, selected.contains(systemDefault.id) { return systemDefault }
            if let first = writable.first(where: { selected.contains($0.id) }) { return first }
        }
        if let systemDefault { return systemDefault }
        return writable.first
    }

    // MARK: - Write (hard events only, explicit user actions)

    /// Creates a single (non-recurring) hard event and commits it immediately.
    func createEvent(title: String, location: String, schedule: ScheduleInput, target: WriteTarget,
                     calendar: Calendar = .current) throws -> SystemCalendarEvent {
        let store = try authorizedStore()
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { throw CalendarWriteError.emptyTitle }
        try Self.validate(schedule: schedule)

        let targetCalendar: EKCalendar
        switch target {
        case .explicit(let calendarID, let calendarTitle):
            let id = calendarID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, let found = store.calendar(withIdentifier: id) else {
                throw CalendarWriteError.targetCalendarUnavailable(calendarTitle)
            }
            guard found.allowsContentModifications else {
                throw CalendarWriteError.targetCalendarUnavailable(found.title.isEmpty ? calendarTitle : found.title)
            }
            targetCalendar = found

        case .automatic(let preferredID, let selectedIDs):
            guard let info = Self.resolveWriteCalendar(from: fetchCalendars(),
                                                       preferredID: preferredID,
                                                       selectedIDs: selectedIDs),
                  let found = store.calendar(withIdentifier: info.id) else {
                throw CalendarWriteError.noWritableCalendar
            }
            guard found.allowsContentModifications else { throw CalendarWriteError.readOnlyCalendar(found.title) }
            targetCalendar = found
        }

        let event = EKEvent(eventStore: store)
        event.calendar = targetCalendar
        event.title = trimmedTitle
        let trimmedLocation = location.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedLocation.isEmpty { event.location = trimmedLocation }
        Self.apply(schedule: schedule, to: event, calendar: calendar)
        try save(event, span: .thisEvent, in: store)
        return Self.snapshot(of: event)
    }

    /// Patches only user-modified fields of an existing Apple Calendar event after checking for external changes.
    ///
    /// - `origin` is always the snapshot the user started editing; field diffs are computed strictly against
    ///   `origin` so "overwrite" never clobbers untouched fields (e.g. an externally updated `location` or
    ///   `structuredLocation`).
    /// - `locateHint` is an optional newer snapshot (from a prior `.externalConflict`/`.staleEvent`) used only
    ///   to locate a rescheduled event and detect if another external change arrived since the warning.
    func updateEvent(origin: EventOrigin,
                     locateHint: EventOrigin? = nil,
                     title: String,
                     location: String,
                     schedule: ScheduleInput,
                     targetCalendarID: String?,
                     span: RecurrenceEditSpan,
                     allowOverwriteExternalChanges: Bool = false,
                     calendar: Calendar = .current) throws -> SystemCalendarEvent {
        let store = try authorizedStore()
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { throw CalendarWriteError.emptyTitle }
        try Self.validate(schedule: schedule)

        let lookup = locateHint ?? origin
        let event = try locateEvent(origin: lookup, in: store, calendar: calendar)
        guard event.calendar?.allowsContentModifications == true else {
            throw CalendarWriteError.readOnlyCalendar(event.calendar?.title ?? "")
        }

        let live = Self.snapshot(of: event)
        let isSeries = event.hasRecurrenceRules || event.isDetached
        if event.isDetached && span == .futureEvents {
            throw CalendarWriteError.detachedCannotApplyFutureSpan
        }

        let trimmedNewLocation = location.trimmingCharacters(in: .whitespacesAndNewlines)
        let originTitle = origin.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let originLocation = origin.location.trimmingCharacters(in: .whitespacesAndNewlines)
        let liveTitle = live.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let liveLocation = live.location.trimmingCharacters(in: .whitespacesAndNewlines)

        // Always diff the user's draft strictly against `origin` (never against `locateHint`/`live`).
        let userChangedTitle = trimmedTitle != originTitle
        let userChangedLocation = trimmedNewLocation != originLocation
        let userChangedSchedule = !Self.matches(schedule: schedule,
                                                isAllDay: origin.isAllDay,
                                                startTime: origin.startTime,
                                                endTime: origin.endTime,
                                                calendar: calendar)
        let requestedCalendarID = targetCalendarID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let userChangedCalendar = !requestedCalendarID.isEmpty && requestedCalendarID != origin.calendarID

        if userChangedCalendar && isSeries {
            throw CalendarWriteError.cannotMoveRecurringEvent
        }

        // Compare `live` against the snapshot the user last saw (`lookup` when overwriting, `origin` otherwise).
        let baseline = allowOverwriteExternalChanges ? lookup : origin
        let baseTitle = baseline.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseLocation = baseline.location.trimmingCharacters(in: .whitespacesAndNewlines)
        let extTitleChanged = liveTitle != baseTitle
        let extLocationChanged = liveLocation != baseLocation
        let extScheduleChanged = !Self.schedulesEqual(live, baseline, calendar: calendar)
        let extCalendarChanged = live.calendarID != baseline.calendarID
        let extIdentityChanged = live.isDetached != baseline.isDetached
            || !Self.occurrenceDatesMatch(live.occurrenceDate, baseline.occurrenceDate,
                                          isAllDay: baseline.isAllDay, calendar: calendar)

        let hasConflict =
            (userChangedTitle && extTitleChanged)
            || (userChangedLocation && extLocationChanged)
            || (userChangedSchedule && extScheduleChanged)
            || (userChangedCalendar && extCalendarChanged)
            || (span == .futureEvents && (extTitleChanged || extLocationChanged || extScheduleChanged || extIdentityChanged))
            || (!allowOverwriteExternalChanges && extIdentityChanged)

        if hasConflict {
            throw CalendarWriteError.externalConflict(live)
        }

        var didMutate = false

        if userChangedCalendar && requestedCalendarID != live.calendarID {
            guard let target = store.calendar(withIdentifier: requestedCalendarID) else {
                throw CalendarWriteError.targetCalendarUnavailable("")
            }
            guard target.allowsContentModifications else { throw CalendarWriteError.readOnlyCalendar(target.title) }
            event.calendar = target
            didMutate = true
        }

        if userChangedTitle && trimmedTitle != liveTitle {
            event.title = trimmedTitle
            didMutate = true
        }

        // Only touch `event.location` when the user actually changed it relative to `origin`,
        // preserving EventKit's `structuredLocation` and any externally updated location.
        if userChangedLocation && trimmedNewLocation != liveLocation {
            event.location = trimmedNewLocation.isEmpty ? nil : trimmedNewLocation
            didMutate = true
        }

        let liveMatchesSchedule = Self.matches(schedule: schedule,
                                               isAllDay: live.isAllDay,
                                               startTime: live.startTime,
                                               endTime: live.endTime,
                                               calendar: calendar)
        if userChangedSchedule && !liveMatchesSchedule {
            Self.apply(schedule: schedule, to: event, calendar: calendar)
            didMutate = true
        }

        guard didMutate else { return live }
        let effectiveSpan: RecurrenceEditSpan = isSeries && !event.isDetached ? span : .thisEvent
        try save(event, span: effectiveSpan, in: store)
        return Self.snapshot(of: event)
    }

    /// Deletes one occurrence (or `span`) of an existing event after verifying it wasn't externally altered.
    func deleteEvent(origin: EventOrigin, span: RecurrenceEditSpan, calendar: Calendar = .current) throws {
        let store = try authorizedStore()
        let event = try locateEvent(origin: origin, in: store, calendar: calendar)
        guard event.calendar?.allowsContentModifications == true else {
            throw CalendarWriteError.readOnlyCalendar(event.calendar?.title ?? "")
        }
        if event.isDetached && span == .futureEvents {
            throw CalendarWriteError.detachedCannotApplyFutureSpan
        }
        let live = Self.snapshot(of: event)
        guard Self.snapshotMatchesOrigin(live, origin, calendar: calendar) else {
            throw CalendarWriteError.staleEvent(live)
        }
        let effectiveSpan: RecurrenceEditSpan = (event.hasRecurrenceRules && !event.isDetached) ? span : .thisEvent
        do {
            try store.remove(event, span: effectiveSpan.ekSpan, commit: true)
        } catch {
            store.reset()
            throw Self.mapEventKitError(error, calendarTitle: event.calendar?.title ?? "")
        }
    }

    private func authorizedStore() throws -> EKEventStore {
        guard Self.isAvailable, let store else { throw CalendarWriteError.unavailable }
        guard currentStatus() == .authorized else { throw CalendarWriteError.unauthorized }
        return store
    }

    private func save(_ event: EKEvent, span: RecurrenceEditSpan, in store: EKEventStore) throws {
        do {
            try store.save(event, span: span.ekSpan, commit: true)
        } catch {
            // Drop the uncommitted change so a later commit cannot flush it by accident.
            store.reset()
            throw Self.mapEventKitError(error, calendarTitle: event.calendar?.title ?? "")
        }
    }

    /// Finds the exact occurrence matching `origin`.
    ///
    /// - For recurring / detached events: strictly requires matching `occurrenceDate` so a detached
    ///   occurrence moved onto another occurrence's start time can never collide with the wrong instance.
    /// - For non-recurring events: matches exact `startDate`, and if externally rescheduled reports
    ///   `.staleEvent` with the live snapshot instead of silently mutating/deleting a different slot.
    private func locateEvent(origin: EventOrigin, in store: EKEventStore, calendar: Calendar) throws -> EKEvent {
        let identifier = origin.externalEventID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !identifier.isEmpty else { throw CalendarWriteError.eventNotFound }
        let window: TimeInterval = 36 * 3600
        let anchorA = origin.occurrenceDate ?? origin.startTime
        let earliest = min(anchorA, origin.startTime).addingTimeInterval(-window)
        let latest = max(anchorA, origin.startTime).addingTimeInterval(window)
        let predicate = store.predicateForEvents(withStart: earliest, end: latest, calendars: nil)

        let candidates = store.events(matching: predicate).filter { event in
            event.eventIdentifier == identifier || event.calendarItemIdentifier == identifier
        }

        if origin.isRecurring || origin.isDetached {
            guard let originOccurrence = origin.occurrenceDate else {
                throw CalendarWriteError.eventNotFound
            }
            let sameOccurrence = candidates.filter { event in
                guard let occ = event.occurrenceDate else { return false }
                return Self.occurrenceDatesMatch(occ, originOccurrence, isAllDay: origin.isAllDay, calendar: calendar)
            }
            // Prefer exact (occurrenceDate + detached state + startDate) match.
            if let exact = sameOccurrence.first(where: { event in
                guard let start = event.startDate else { return false }
                let startMatches = origin.isAllDay
                    ? calendar.isDate(start, inSameDayAs: origin.startTime)
                    : abs(start.timeIntervalSince(origin.startTime)) < 1
                return startMatches && event.isDetached == origin.isDetached
            }) {
                return exact
            }
            // Only accept an unambiguous occurrenceDate match (e.g. this exact occurrence was rescheduled externally).
            if sameOccurrence.count == 1, let single = sameOccurrence.first {
                return single
            }
            throw CalendarWriteError.eventNotFound
        }

        // Non-recurring event.
        let singleCandidates = candidates.filter { !$0.hasRecurrenceRules && !$0.isDetached }
        if let exact = singleCandidates.first(where: { event in
            guard let start = event.startDate else { return false }
            return origin.isAllDay
                ? calendar.isDate(start, inSameDayAs: origin.startTime)
                : abs(start.timeIntervalSince(origin.startTime)) < 1
        }) {
            return exact
        }
        if let moved = singleCandidates.first {
            throw CalendarWriteError.staleEvent(Self.snapshot(of: moved))
        }
        if let fetched = store.event(withIdentifier: identifier),
           !fetched.hasRecurrenceRules, !fetched.isDetached {
            throw CalendarWriteError.staleEvent(Self.snapshot(of: fetched))
        }
        throw CalendarWriteError.eventNotFound
    }

    private static func validate(schedule: ScheduleInput) throws {
        switch schedule {
        case .allDay(let range):
            guard range.endDay >= range.startDay else { throw CalendarWriteError.invalidRange }
        case .timed(let start, let end):
            guard end >= start else { throw CalendarWriteError.invalidRange }
        }
    }

    private static func apply(schedule: ScheduleInput, to event: EKEvent, calendar: Calendar) {
        switch schedule {
        case .allDay(let range):
            let bounds = CalendarGapEngine.eventKitAllDayBounds(for: range, calendar: calendar)
            event.isAllDay = true
            event.startDate = bounds.start
            event.endDate = bounds.end
        case .timed(let start, let end):
            event.isAllDay = false
            event.startDate = start
            event.endDate = max(start, end)
        }
    }

    private static func matches(schedule: ScheduleInput, isAllDay: Bool, startTime: Date, endTime: Date,
                                calendar: Calendar) -> Bool {
        switch schedule {
        case .allDay(let range):
            guard isAllDay else { return false }
            let existing = CalendarGapEngine.inclusiveAllDayRange(startTime: startTime, endTime: endTime, calendar: calendar)
            return existing == range
        case .timed(let start, let end):
            guard !isAllDay else { return false }
            return abs(startTime.timeIntervalSince(start)) < 1 && abs(endTime.timeIntervalSince(end)) < 1
        }
    }

    private static func schedulesEqual(_ live: SystemCalendarEvent, _ origin: EventOrigin, calendar: Calendar) -> Bool {
        guard live.isAllDay == origin.isAllDay else { return false }
        if live.isAllDay {
            let a = CalendarGapEngine.inclusiveAllDayRange(startTime: live.startTime, endTime: live.endTime, calendar: calendar)
            let b = CalendarGapEngine.inclusiveAllDayRange(startTime: origin.startTime, endTime: origin.endTime, calendar: calendar)
            return a == b
        }
        return abs(live.startTime.timeIntervalSince(origin.startTime)) < 1
            && abs(live.endTime.timeIntervalSince(origin.endTime)) < 1
    }

    private static func occurrenceDatesMatch(_ lhs: Date?, _ rhs: Date?, isAllDay: Bool,
                                             calendar: Calendar) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case let (l?, r?):
            return isAllDay ? calendar.isDate(l, inSameDayAs: r) : abs(l.timeIntervalSince(r)) < 1
        default:
            return false
        }
    }

    private static func snapshotMatchesOrigin(_ live: SystemCalendarEvent, _ origin: EventOrigin,
                                              calendar: Calendar) -> Bool {
        live.title.trimmingCharacters(in: .whitespacesAndNewlines) == origin.title.trimmingCharacters(in: .whitespacesAndNewlines)
            && live.location.trimmingCharacters(in: .whitespacesAndNewlines) == origin.location.trimmingCharacters(in: .whitespacesAndNewlines)
            && live.calendarID == origin.calendarID
            && live.isDetached == origin.isDetached
            && occurrenceDatesMatch(live.occurrenceDate, origin.occurrenceDate, isAllDay: origin.isAllDay, calendar: calendar)
            && schedulesEqual(live, origin, calendar: calendar)
    }

    private static func mapEventKitError(_ error: any Error, calendarTitle: String) -> CalendarWriteError {
        let nsError = error as NSError
        guard nsError.domain == EKErrorDomain, let code = EKError.Code(rawValue: nsError.code) else {
            return .saveFailed(error.localizedDescription)
        }
        switch code {
        case .eventNotMutable, .objectBelongsToDifferentStore:
            return .eventNotMutable
        case .invitesCannotBeMoved:
            return .invitesCannotBeMoved
        case .calendarReadOnly, .calendarIsImmutable, .calendarDoesNotAllowEvents, .sourceDoesNotAllowEvents:
            return .readOnlyCalendar(calendarTitle)
        case .eventStoreNotAuthorized:
            return .unauthorized
        case .invalidSpan:
            return .detachedCannotApplyFutureSpan
        case .startDateCollidesWithOtherOccurrence:
            return .saveFailed("修改后的时间与该重复日程的另一场次冲突，请换个时间再试。")
        case .durationGreaterThanRecurrence:
            return .saveFailed("日程持续时间不能超过它的重复周期。")
        case .datesInverted, .noStartDate, .noEndDate:
            return .invalidRange
        case .structuredLocationsNotSupported:
            return .saveFailed("目标日历不支持该地点格式。")
        default:
            return .saveFailed(error.localizedDescription)
        }
    }

    private static func snapshot(of event: EKEvent) -> SystemCalendarEvent {
        let start: Date = event.startDate ?? Date()
        let end: Date = event.endDate ?? start
        let occurrence: Date? = event.occurrenceDate
        let identifier = event.eventIdentifier ?? event.calendarItemIdentifier
        return SystemCalendarEvent(
            id: "\(identifier)-\(Int((occurrence ?? start).timeIntervalSince1970))",
            title: event.title ?? "",
            startTime: start,
            endTime: max(start, end),
            isAllDay: event.isAllDay,
            location: event.location ?? "",
            calendarID: event.calendar?.calendarIdentifier ?? "",
            calendarTitle: event.calendar?.title ?? "",
            externalEventID: identifier,
            isReadOnly: !(event.calendar?.allowsContentModifications ?? false),
            isRecurring: event.hasRecurrenceRules || event.isDetached,
            isDetached: event.isDetached,
            occurrenceDate: occurrence
        )
    }

    // MARK: - Change observation

    /// Calls `onChange` on the main actor whenever the system calendar database changes.
    func startObservingChanges(onChange: @escaping @MainActor () -> Void) {
        stopObservingChanges()
        guard let store else { return }
        changeObserver = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged,
            object: store,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated { onChange() }
        }
    }

    func stopObservingChanges() {
        if let changeObserver {
            NotificationCenter.default.removeObserver(changeObserver)
        }
        changeObserver = nil
    }

    /// Call on app termination.
    func shutdown() {
        stopObservingChanges()
        eventStore = nil
    }

    // MARK: - Helpers

    private static func map(_ status: EKAuthorizationStatus) -> AccessStatus {
        switch status {
        case .notDetermined: return .notDetermined
        case .restricted: return .restricted
        case .denied: return .denied
        case .fullAccess: return .authorized
        case .writeOnly: return .writeOnly
        @unknown default: return .error("未知的日历授权状态（\(status.rawValue)）")
        }
    }

    private static func isSubscribed(_ calendar: EKCalendar) -> Bool {
        calendar.isSubscribed || calendar.type == .subscription || calendar.type == .birthday
    }

    /// Nonisolated so the completion closure is not main-actor isolated (EventKit calls it on a
    /// background queue; an isolated closure would trip Swift 6's runtime isolation check).
    private nonisolated static func requestFullAccess(
        on store: EKEventStore,
        completion: @escaping @Sendable (Bool, (any Error)?) -> Void
    ) {
        store.requestFullAccessToEvents { granted, error in
            completion(granted, error)
        }
    }

    /// Chinese explanation for the Settings banner.
    static func description(for status: AccessStatus, enabled: Bool, calendarCount: Int,
                            writableCount: Int = 0) -> String {
        switch status {
        case .unavailable:
            return "当前以裸可执行文件运行（非 .app 包），无法访问系统日历。请通过 /Applications/LabForge.app 启动后再开启。"
        case .notDetermined:
            return enabled
                ? "正在等待日历授权……"
                : "开启后，LabForge 会读取今日固定日程来计算专注空档，也能直接在这里新建、修改或删除硬日程并同步到 Apple 日历。首次开启时 macOS 会请求日历权限。"
        case .authorized:
            guard enabled else { return "已获日历授权，当前未开启日程同步。" }
            let scope = calendarCount > 0 ? "已选 \(calendarCount) 个日历" : "全部个人日历"
            let write = writableCount > 0
                ? "可写入 \(writableCount) 个日历"
                : "暂无可写入的日历（只能读取）"
            return "已开启双向同步：读取\(scope)，\(write)。只同步硬日程，不碰待办；数据只在本机 EventKit 中读写，绝不上传第三方服务器。"
        case .denied:
            return "日历权限已被拒绝。请前往「系统设置 → 隐私与安全性 → 日历 → LabForge」允许完全访问后再试。"
        case .restricted:
            return "日历访问受系统限制（如家长控制或设备管理），LabForge 无法读取或写入日程。"
        case .writeOnly:
            return "当前仅有「只能添加事件」权限，无法读取或编辑日程。请在「系统设置 → 隐私与安全性 → 日历」中改为完全访问。"
        case .error(let message):
            return "访问日历失败：\(message)"
        }
    }
}
