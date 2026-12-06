import Foundation
import UserNotifications

/// Local notifications for LabForge on iOS: daily check-in reminder, evening shutdown reminder and —
/// critically on iPhone — *scheduled* focus / rest completion alerts, so the user is notified on time
/// even when the phone is locked and the app is suspended.
///
/// Every `UNUserNotificationCenter` callback is bridged through `nonisolated static` checked
/// continuations so Swift 6 strict concurrency (iOS 18 SDK) sees no main-actor closures being called
/// from UserNotifications' background queues.
@MainActor
final class IOSNotificationService {

    enum Status: Equatable, Sendable {
        case notDetermined
        case denied
        case authorized(scheduled: Bool)
        case error(String)
    }

    static let reminderIdentifier = "com.labforge.ios.daily-reminder"
    static let shutdownReminderIdentifier = "com.labforge.ios.shutdown-reminder"
    static let focusCompletionIdentifier = "com.labforge.ios.focus-completion"
    static let restCompletionIdentifier = "com.labforge.ios.rest-completion"

    // MARK: Status

    func currentStatus() async -> Status {
        switch await Self.fetchAuthorizationStatus() {
        case .notDetermined:
            return .notDetermined
        case .denied:
            return .denied
        case .authorized, .provisional, .ephemeral:
            let scheduled = await Self.hasPendingRequest(identifier: Self.reminderIdentifier)
            return .authorized(scheduled: scheduled)
        @unknown default:
            return .notDetermined
        }
    }

    /// Asks for permission when it has never been requested. Returns whether alerts may be shown.
    @discardableResult
    func ensureAuthorization() async -> Bool {
        switch await Self.fetchAuthorizationStatus() {
        case .authorized, .provisional, .ephemeral:
            return true
        case .notDetermined:
            return (try? await Self.requestAuthorization()) ?? false
        default:
            return false
        }
    }

    // MARK: Repeating reminders

    func scheduleDailyReminder(hour: Int, minute: Int) async -> Status {
        await scheduleRepeating(
            identifier: Self.reminderIdentifier,
            title: "LabForge · 今天的高峰 4 小时",
            body: "不用和早起的人比，状态来了就是好时候。准备好了就打个卡，先专注 15 分钟，热起来再说。",
            hour: hour, minute: minute)
    }

    func cancelDailyReminder() {
        Self.removePending([Self.reminderIdentifier])
    }

    func scheduleShutdownReminder(hour: Int, minute: Int) async -> Status {
        await scheduleRepeating(
            identifier: Self.shutdownReminderIdentifier,
            title: "LabForge · 到点下班啦",
            body: "今天已经够努力了，开启收工仪式：把未完正事留给明天，安心去放松和睡觉。",
            hour: hour, minute: minute)
    }

    func cancelShutdownReminder() {
        Self.removePending([Self.shutdownReminderIdentifier])
    }

    private func scheduleRepeating(identifier: String, title: String, body: String,
                                   hour: Int, minute: Int) async -> Status {
        do {
            let status = await Self.fetchAuthorizationStatus()
            try Task.checkCancellation()
            if status == .notDetermined {
                guard try await Self.requestAuthorization() else { return .denied }
            } else if status == .denied {
                return .denied
            }
            try Task.checkCancellation()
            var components = DateComponents()
            components.hour = hour
            components.minute = minute
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: true)
            try await Self.add(identifier: identifier, title: title, body: body, trigger: trigger)
            return .authorized(scheduled: true)
        } catch {
            return .error(error.localizedDescription)
        }
    }

    // MARK: Focus & rest completion (fires while the iPhone is locked)

    /// Schedules (replacing any previous one) the "focus block finished" alert for `endDate`.
    func scheduleFocusCompletion(at endDate: Date, minutes: Int, taskTitle: String?) async {
        Self.removePending([Self.focusCompletionIdentifier])
        let interval = endDate.timeIntervalSinceNow
        guard interval > 1, await isAuthorized() else { return }
        let task = taskTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let body = task.isEmpty
            ? "完成了 \(minutes) 分钟专注。计时仍在继续——回来选择收工休息，或顺手再做一会儿。"
            : "「\(task)」专注了 \(minutes) 分钟。计时仍在继续——回来选择收工休息，或顺手再做一会儿。"
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
        try? await Self.add(identifier: Self.focusCompletionIdentifier,
                            title: "LabForge · 这一轮专注完成了", body: body, trigger: trigger,
                            timeSensitive: true)
    }

    func cancelFocusCompletion() {
        Self.removePending([Self.focusCompletionIdentifier])
        Self.removeDelivered([Self.focusCompletionIdentifier])
    }

    func scheduleRestCompletion(at endDate: Date, isPowerNap: Bool) async {
        Self.removePending([Self.restCompletionIdentifier])
        let interval = endDate.timeIntervalSinceNow
        guard interval > 1, await isAuthorized() else { return }
        let title = isPowerNap ? "LabForge · 20 分钟午睡结束" : "LabForge · 休息结束"
        let body = isPowerNap ? "刚好重启大脑，喝口水伸个懒腰，准备好了再开下一轮。"
                              : "准备好了就再来 15 分钟，不急。"
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
        try? await Self.add(identifier: Self.restCompletionIdentifier, title: title, body: body,
                            trigger: trigger, timeSensitive: true)
    }

    func cancelRestCompletion() {
        Self.removePending([Self.restCompletionIdentifier])
        Self.removeDelivered([Self.restCompletionIdentifier])
    }

    /// Immediate gentle nudge (e.g. the runaway guard closed a forgotten session).
    func postGentleNudge(title: String, body: String) async {
        guard await isAuthorized() else { return }
        try? await Self.add(identifier: "com.labforge.ios.nudge.\(UUID().uuidString)",
                            title: title, body: body, trigger: nil)
    }

    private func isAuthorized() async -> Bool {
        switch await Self.fetchAuthorizationStatus() {
        case .authorized, .provisional, .ephemeral: return true
        default: return false
        }
    }

    // MARK: Nonisolated SDK bridges

    private nonisolated static func fetchAuthorizationStatus() async -> UNAuthorizationStatus {
        await withCheckedContinuation { (continuation: CheckedContinuation<UNAuthorizationStatus, Never>) in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                continuation.resume(returning: settings.authorizationStatus)
            }
        }
    }

    private nonisolated static func hasPendingRequest(identifier: String) async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            UNUserNotificationCenter.current().getPendingNotificationRequests { requests in
                continuation.resume(returning: requests.contains { $0.identifier == identifier })
            }
        }
    }

    private nonisolated static func requestAuthorization() async throws -> Bool {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Bool, Error>) in
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: granted)
                }
            }
        }
    }

    private nonisolated static func add(identifier: String, title: String, body: String,
                                        trigger: UNNotificationTrigger?, timeSensitive: Bool = false) async throws {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        if timeSensitive { content.interruptionLevel = .timeSensitive }
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            UNUserNotificationCenter.current().add(request) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    private nonisolated static func removePending(_ identifiers: [String]) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    private nonisolated static func removeDelivered(_ identifiers: [String]) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    // MARK: Copy

    static func description(for status: Status, enabled: Bool, hour: Int, minute: Int) -> String {
        let time = String(format: "%02d:%02d", hour, minute)
        switch status {
        case .notDetermined:
            return enabled ? "正在等待通知授权……" : "开启后，LabForge 会在每天 \(time) 温和地提醒你打卡。首次开启时 iOS 会请求通知权限。"
        case .denied:
            return "通知权限已被拒绝。请前往「设置 → 通知 → LabForge」允许通知后再试。"
        case .authorized(let scheduled):
            if enabled && scheduled { return "已开启：每天 \(time) 提醒你进入实验室打卡。" }
            if enabled { return "已获通知授权，但提醒尚未排程，请重新切换一次开关。" }
            return "已获通知授权，专注与休息到点时会准时提醒你（锁屏也会）。"
        case .error(let message):
            return "设置提醒失败：\(message)"
        }
    }
}
