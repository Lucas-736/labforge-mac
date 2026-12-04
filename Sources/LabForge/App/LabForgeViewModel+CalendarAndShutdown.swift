import AppKit
import Foundation
import LabForgeCore

/// v1.3/v1.4: "日历 ≠ 待办" hard schedule (manual + bidirectional Apple Calendar), single-task「四堵墙」wall mode
/// and the evening shutdown ritual. Calendar access, the shutdown reminder, the Power Nap and the ritual
/// completion live in `LabForgeViewModel.swift` because they touch private services and timer state.
extension LabForgeViewModel {

    // MARK: Hard schedule — settings

    var calendarIntegrationEnabled: Bool { data.settings.calendarIntegrationEnabled }

    var isCalendarAvailable: Bool { CalendarSyncService.isAvailable }

    var calendarStatusText: String {
        CalendarSyncService.description(for: calendarAccessStatus, enabled: calendarIntegrationEnabled,
                                        calendarCount: data.settings.selectedCalendarIDs.count,
                                        writableCount: writableSystemCalendars.count)
    }

    /// Apple calendars that accept new / edited events (empty unless connected & authorized).
    var writableSystemCalendars: [CalendarSyncService.SystemCalendarInfo] {
        systemCalendars.filter(\.allowsContentModifications)
    }

    var canWriteToAppleCalendar: Bool {
        calendarIntegrationEnabled && calendarAccessStatus == .authorized && !writableSystemCalendars.isEmpty
    }

    /// Preferred Apple calendar for new hard events; `""` = follow the system default calendar.
    var defaultWriteCalendarID: String {
        get { data.settings.defaultWriteCalendarID }
        set {
            guard newValue != data.settings.defaultWriteCalendarID else { return }
            updateSettings { $0.defaultWriteCalendarID = newValue }
        }
    }

    /// Opens 系统设置 → 隐私与安全性 → 日历.
    func openCalendarPrivacySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") else { return }
        NSWorkspace.shared.open(url)
    }

    func isCalendarSelected(id: String) -> Bool {
        data.settings.selectedCalendarIDs.contains(id)
    }

    /// Adds / removes a system calendar from the read set (empty = all personal calendars).
    func toggleSelectedCalendar(id: String) {
        var ids = data.settings.selectedCalendarIDs
        if let i = ids.firstIndex(of: id) { ids.remove(at: i) } else { ids.append(id) }
        guard updateSettings({ $0.selectedCalendarIDs = ids }) else { return }
        refreshCalendarSync()
    }

    // MARK: Hard schedule — manual events

    /// Adds a manual fixed-time or all-day event using normalized bounds. Returns an error message on failure.
    func addManualHardEventResult(title: String, location: String = "",
                                  schedule: CalendarSyncService.ScheduleInput) -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            let msg = "请先写下日程名称。"
            show(msg, .error)
            return msg
        }
        let isAllDay: Bool
        let start: Date
        let end: Date
        switch schedule {
        case .allDay(let range):
            guard range.endDay >= range.startDay else {
                let msg = "结束日期不能早于开始日期。"
                show(msg, .error)
                return msg
            }
            let bounds = CalendarGapEngine.localAllDayStorageBounds(for: range, calendar: calendar)
            isAllDay = true
            start = bounds.start
            end = bounds.end
        case .timed(let s, let e):
            guard e >= s else {
                let msg = "结束时间不能早于开始时间。"
                show(msg, .error)
                return msg
            }
            isAllDay = false
            start = s
            end = e
        }
        let event = HardEvent(title: trimmed, startTime: start, endTime: end, isAllDay: isAllDay,
                              location: location.trimmingCharacters(in: .whitespacesAndNewlines), source: .manual)
        if let err = commitPlanningResult({ $0.manualEvents.append(event) }) {
            show(err, .error)
            return err
        }
        updateIdleClock()
        show("已添加今日硬日程。", .success)
        return nil
    }

    /// Adds a manual fixed-time event. Returns `false` for an empty title, an inverted range or a failed save.
    @discardableResult
    func addManualHardEvent(title: String, startTime: Date, endTime: Date, isAllDay: Bool = false,
                            location: String = "") -> Bool {
        let schedule: CalendarSyncService.ScheduleInput
        if isAllDay {
            let range = CalendarGapEngine.inclusiveAllDayRange(startTime: startTime, endTime: endTime, calendar: calendar)
            schedule = .allDay(range)
        } else {
            schedule = .timed(start: startTime, end: endTime)
        }
        return addManualHardEventResult(title: title, location: location, schedule: schedule) == nil
    }

    /// Edits a manual event in place, preserving multi-day all-day ranges. Returns an error message on failure.
    func updateManualHardEventResult(id: String, title: String, location: String,
                                     schedule: CalendarSyncService.ScheduleInput) -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            let msg = "请先写下日程名称。"
            show(msg, .error)
            return msg
        }
        let isAllDay: Bool
        let start: Date
        let end: Date
        switch schedule {
        case .allDay(let range):
            guard range.endDay >= range.startDay else {
                let msg = "结束日期不能早于开始日期。"
                show(msg, .error)
                return msg
            }
            let bounds = CalendarGapEngine.localAllDayStorageBounds(for: range, calendar: calendar)
            isAllDay = true
            start = bounds.start
            end = bounds.end
        case .timed(let s, let e):
            guard e >= s else {
                let msg = "结束时间不能早于开始时间。"
                show(msg, .error)
                return msg
            }
            isAllDay = false
            start = s
            end = e
        }
        guard let index = data.manualEvents.firstIndex(where: { $0.id == id }) else {
            let msg = "找不到这条硬日程，可能已被删除。"
            show(msg, .error)
            return msg
        }
        var updated = data.manualEvents[index]
        updated.title = trimmed
        updated.isAllDay = isAllDay
        updated.startTime = start
        updated.endTime = end
        updated.location = location.trimmingCharacters(in: .whitespacesAndNewlines)
        if let err = commitPlanningResult({ data in
            if let i = data.manualEvents.firstIndex(where: { $0.id == id }) { data.manualEvents[i] = updated }
        }) {
            show(err, .error)
            return err
        }
        updateIdleClock()
        show("已保存修改。", .success)
        return nil
    }

    /// Edits a manual event in place. Returns `false` for an empty title, an inverted range or a failed save.
    @discardableResult
    func updateManualHardEvent(id: String, title: String, startTime: Date, endTime: Date, isAllDay: Bool,
                               location: String) -> Bool {
        let schedule: CalendarSyncService.ScheduleInput
        if isAllDay {
            let range = CalendarGapEngine.inclusiveAllDayRange(startTime: startTime, endTime: endTime, calendar: calendar)
            schedule = .allDay(range)
        } else {
            schedule = .timed(start: startTime, end: endTime)
        }
        return updateManualHardEventResult(id: id, title: title, location: location, schedule: schedule) == nil
    }

    func deleteManualHardEvent(id: String) {
        guard data.manualEvents.contains(where: { $0.id == id }) else { return }
        if commitPlanning({ $0.manualEvents.removeAll { $0.id == id } }) {
            updateIdleClock()
            show("已删除这条硬日程。", .info)
        }
    }

    // MARK: Hard schedule — derived

    /// Today's fixed events (system calendar when enabled + ICS subscriptions + manual), all-day first, then by time.
    var todayHardEvents: [HardEvent] {
        CalendarGapEngine.events(on: now,
                                 from: (calendarIntegrationEnabled ? systemTodayEvents : []) + icsSubscribedEvents
                                     + data.manualEvents,
                                 calendar: calendar)
    }

    var nextHardEventInsight: CalendarGapEngine.NextEventInsight? {
        CalendarGapEngine.nextInsight(from: todayHardEvents, now: now, calendar: calendar)
    }

    var remainingFreeGaps: [CalendarGapEngine.FreeGap] {
        let settings = data.settings
        return CalendarGapEngine.remainingFreeGaps(
            from: todayHardEvents, now: now,
            shutdownHour: settings.shutdownEnabled ? settings.shutdownHour : nil,
            shutdownMinute: settings.shutdownEnabled ? settings.shutdownMinute : nil,
            calendar: calendar)
    }

    // MARK: Single-task wall

    var singleTaskWallModeEnabled: Bool {
        get { data.settings.singleTaskWallModeEnabled }
        set {
            guard newValue != data.settings.singleTaskWallModeEnabled,
                  updateSettings({ $0.singleTaskWallModeEnabled = newValue }) else { return }
            isWallModeTemporarilyExpanded = false
            show(newValue ? "已开启单任务「四堵墙」：专注时只看眼前这一件。" : "已关闭单任务隔离模式。", .info)
        }
    }

    var isInSingleTaskWallMode: Bool {
        isActive && data.settings.singleTaskWallModeEnabled && !isWallModeTemporarilyExpanded
    }

    // MARK: Shutdown ritual — settings

    var shutdownEnabled: Bool {
        get { data.settings.shutdownEnabled }
        set {
            guard newValue != data.settings.shutdownEnabled,
                  updateSettings({ $0.shutdownEnabled = newValue }) else { return }
            syncShutdownReminder(showFeedback: true)
            updateIdleClock()
        }
    }

    var shutdownHour: Int { data.settings.shutdownHour }
    var shutdownMinute: Int { data.settings.shutdownMinute }

    /// Today's shutdown time (for the `DatePicker`); setting it clamps and reschedules the reminder.
    var shutdownTime: Date {
        get {
            calendar.date(bySettingHour: data.settings.shutdownHour, minute: data.settings.shutdownMinute,
                          second: 0, of: now) ?? now
        }
        set {
            let c = calendar.dateComponents([.hour, .minute], from: newValue)
            let hour = min(max(c.hour ?? 22, 0), 23)
            let minute = min(max(c.minute ?? 30, 0), 59)
            guard hour != data.settings.shutdownHour || minute != data.settings.shutdownMinute,
                  updateSettings({ $0.shutdownHour = hour; $0.shutdownMinute = minute }) else { return }
            if data.settings.shutdownEnabled { syncShutdownReminder(showFeedback: false) }
            updateIdleClock()
        }
    }

    var shutdownTimeLabel: String {
        String(format: "%02d:%02d", data.settings.shutdownHour, data.settings.shutdownMinute)
    }

    // MARK: Shutdown ritual — state

    var isShutdownDue: Bool {
        CalendarGapEngine.isShutdownDue(now: now, enabled: data.settings.shutdownEnabled,
                                        hour: data.settings.shutdownHour, minute: data.settings.shutdownMinute,
                                        completedDateKey: completedShutdownDateKey, calendar: calendar)
    }

    var isShutdownCompletedToday: Bool { completedShutdownDateKey == todayKey }

    /// Today's unfinished core tasks (preview for "顺延到明天").
    var unfinishedDailyFocusTasks: [TaskItem] {
        dailyFocusTasks.filter { !$0.isCompleted }
    }

    func openShutdownRitual() {
        isShutdownSheetPresented = true
        openDashboard(tab: selectedTab)
    }

    /// 「今晚略过」: quiet until tomorrow without touching any data.
    func dismissShutdownForToday() {
        markShutdownCompletedToday()
        isShutdownSheetPresented = false
        show("好的，今晚不再提醒。记得早点休息。", .info)
    }
}
