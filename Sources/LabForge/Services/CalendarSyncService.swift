import EventKit
import Foundation

/// Strictly read-only bridge to the macOS system calendar (EventKit).
///
/// LabForge never calls `save`, `remove`, `commit` or any other mutating `EKEventStore` API —
/// it only reads today's fixed appointments so focus gaps can be computed between them.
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
    }

    struct SystemCalendarEvent: Identifiable, Hashable, Sendable {
        /// Stable per occurrence: `"<eventIdentifier>-<startDate epoch seconds>"`.
        let id: String
        let title: String
        let startTime: Date
        let endTime: Date
        let isAllDay: Bool
        let location: String
        let calendarID: String
        let calendarTitle: String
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

    /// Requests full (read) access. EventKit has no read-only grant; LabForge simply never writes.
    func requestReadAccess() async -> AccessStatus {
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

    // MARK: - Read-only queries

    /// Event calendars, non-subscribed first, then by source title, then by title.
    func fetchCalendars() -> [SystemCalendarInfo] {
        guard currentStatus() == .authorized, let store else { return [] }
        return store.calendars(for: .event)
            .map { calendar in
                SystemCalendarInfo(
                    id: calendar.calendarIdentifier,
                    title: calendar.title,
                    sourceTitle: calendar.source?.title ?? "",
                    isSubscribed: Self.isSubscribed(calendar)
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
                let identifier = event.eventIdentifier ?? event.calendarItemIdentifier
                return SystemCalendarEvent(
                    id: "\(identifier)-\(Int(start.timeIntervalSince1970))",
                    title: event.title ?? "",
                    startTime: start,
                    endTime: max(start, end),
                    isAllDay: event.isAllDay,
                    location: event.location ?? "",
                    calendarID: event.calendar?.calendarIdentifier ?? "",
                    calendarTitle: event.calendar?.title ?? ""
                )
            }
            .sorted { lhs, rhs in
                lhs.startTime != rhs.startTime ? lhs.startTime < rhs.startTime : lhs.id < rhs.id
            }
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
    static func description(for status: AccessStatus, enabled: Bool, calendarCount: Int) -> String {
        switch status {
        case .unavailable:
            return "当前以裸可执行文件运行（非 .app 包），无法读取系统日历。请通过 /Applications/LabForge.app 启动后再开启。"
        case .notDetermined:
            return enabled
                ? "正在等待日历授权……"
                : "开启后，LabForge 会以只读方式读取今日固定日程，用来计算可用的专注空档。首次开启时 macOS 会请求日历权限。"
        case .authorized:
            guard enabled else { return "已获日历授权，当前未开启日程同步。" }
            return calendarCount > 0
                ? "已开启：只读同步 \(calendarCount) 个日历，绝不修改或上传任何日历数据。"
                : "已开启：未选择具体日历，默认只读同步全部个人日历。"
        case .denied:
            return "日历权限已被拒绝。请前往「系统设置 → 隐私与安全性 → 日历 → LabForge」允许完全访问后再试。"
        case .restricted:
            return "日历访问受系统限制（如家长控制或设备管理），LabForge 无法读取日程。"
        case .writeOnly:
            return "当前仅有「只能添加事件」权限，无法读取日程。请在「系统设置 → 隐私与安全性 → 日历」中改为完全访问。"
        case .error(let message):
            return "读取日历失败：\(message)"
        }
    }
}
