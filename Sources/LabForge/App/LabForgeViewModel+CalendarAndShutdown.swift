import Foundation
import LabForgeCore

/// v1.3: "日历 ≠ 待办" hard schedule (manual + read-only Apple Calendar), single-task「四堵墙」wall mode
/// and the evening shutdown ritual. Calendar access, the shutdown reminder, the Power Nap and the ritual
/// completion live in `LabForgeViewModel.swift` because they touch private services and timer state.
extension LabForgeViewModel {

    // MARK: Hard schedule — settings

    var calendarIntegrationEnabled: Bool { data.settings.calendarIntegrationEnabled }

    var isCalendarAvailable: Bool { CalendarSyncService.isAvailable }

    var calendarStatusText: String {
        CalendarSyncService.description(for: calendarAccessStatus, enabled: calendarIntegrationEnabled,
                                        calendarCount: data.settings.selectedCalendarIDs.count)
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

    /// Adds a manual fixed-time event. Returns `false` for an empty title, an inverted range or a failed save.
    @discardableResult
    func addManualHardEvent(title: String, startTime: Date, endTime: Date, isAllDay: Bool = false,
                            location: String = "") -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            show("请先写下日程名称。", .error)
            return false
        }
        guard endTime >= startTime else {
            show("结束时间不能早于开始时间。", .error)
            return false
        }
        let event = HardEvent(title: trimmed, startTime: startTime, endTime: endTime, isAllDay: isAllDay,
                              location: location.trimmingCharacters(in: .whitespacesAndNewlines), source: .manual)
        guard commitPlanning({ $0.manualEvents.append(event) }) else { return false }
        updateIdleClock()
        show("已添加今日硬日程。", .success)
        return true
    }

    func deleteManualHardEvent(id: String) {
        guard data.manualEvents.contains(where: { $0.id == id }) else { return }
        if commitPlanning({ $0.manualEvents.removeAll { $0.id == id } }) {
            updateIdleClock()
            show("已删除这条硬日程。", .info)
        }
    }

    // MARK: Hard schedule — derived

    /// Today's fixed events (system calendar when enabled + manual), all-day first, then by time.
    var todayHardEvents: [HardEvent] {
        CalendarGapEngine.events(on: now, from: (calendarIntegrationEnabled ? systemTodayEvents : []) + data.manualEvents,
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
