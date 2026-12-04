import Foundation
import UserNotifications

/// Bundle-guarded daily check-in reminder.
///
/// `UNUserNotificationCenter.current()` raises an uncatchable Objective-C exception when the process
/// is not running from a real `.app` bundle (e.g. `swift run` / bare executable), so every access goes
/// through `isAvailable` first.
@MainActor
final class NotificationService {

    enum Status: Equatable {
        case unavailable
        case notDetermined
        case denied
        case authorized(scheduled: Bool)
        case error(String)
    }

    static let reminderIdentifier = "com.labforge.app.daily-reminder"
    static let shutdownReminderIdentifier = "com.labforge.app.shutdown-reminder"

    /// `true` only inside a real `.app` bundle with a bundle identifier.
    static var isAvailable: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    private var center: UNUserNotificationCenter? {
        Self.isAvailable ? UNUserNotificationCenter.current() : nil
    }

    /// Current authorization + scheduling state.
    func currentStatus() async -> Status {
        guard Self.isAvailable else { return .unavailable }
        let authStatus = await Self.fetchAuthorizationStatus()
        switch authStatus {
        case .notDetermined:
            return .notDetermined
        case .denied:
            return .denied
        case .authorized, .provisional, .ephemeral:
            let scheduled = await Self.hasPendingReminder(identifier: Self.reminderIdentifier)
            return .authorized(scheduled: scheduled)
        @unknown default:
            return .notDetermined
        }
    }

    /// Requests permission if needed and (re)schedules the daily reminder.
    func scheduleDailyReminder(hour: Int, minute: Int) async -> Status {
        await scheduleRepeating(
            identifier: Self.reminderIdentifier,
            title: "LabForge · 今天的高峰 4 小时",
            body: "不用和早起的人比，状态来了就是好时候。准备好了就打个卡，先专注 15 分钟，热起来再说。",
            hour: hour,
            minute: minute
        )
    }

    func cancelDailyReminder() {
        center?.removePendingNotificationRequests(withIdentifiers: [Self.reminderIdentifier])
    }

    /// Requests permission if needed and (re)schedules the daily "shutdown ritual" reminder.
    func scheduleShutdownReminder(hour: Int, minute: Int) async -> Status {
        await scheduleRepeating(
            identifier: Self.shutdownReminderIdentifier,
            title: "LabForge · 到点下班啦",
            body: "今天已经够努力了，开启收工仪式：把未完正事留给明天，安心去放松和睡觉。",
            hour: hour,
            minute: minute
        )
    }

    func cancelShutdownReminder() {
        center?.removePendingNotificationRequests(withIdentifiers: [Self.shutdownReminderIdentifier])
    }

    private func scheduleRepeating(identifier: String, title: String, body: String, hour: Int, minute: Int) async -> Status {
        guard Self.isAvailable else { return .unavailable }
        do {
            let authStatus = await Self.fetchAuthorizationStatus()
            try Task.checkCancellation()
            if authStatus == .notDetermined {
                let granted = try await Self.requestAuthorization()
                if !granted { return .denied }
            } else if authStatus == .denied {
                return .denied
            }

            try Task.checkCancellation()
            try await Self.addDailyRequest(identifier: identifier, title: title, body: body, hour: hour, minute: minute)
            return .authorized(scheduled: true)
        } catch {
            return .error(error.localizedDescription)
        }
    }

    // MARK: - One-shot notifications (silent no-op if unavailable or not authorized)

    /// Delivered immediately when a focus block finishes.
    func postFocusCompletedNotification(minutes: Int, taskTitle: String?) async {
        let task = taskTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let body = task.isEmpty
            ? "完成了 \(minutes) 分钟专注。起身喝口水、看看远处，再决定下一轮。"
            : "「\(task)」专注了 \(minutes) 分钟。起身喝口水、看看远处，再决定下一轮。"
        await postOneShot(prefix: "focus-completed", title: "LabForge · 这一轮专注完成了", body: body)
    }

    /// Gentle, non-judgmental nudge (e.g. a focus guard reminder while LabForge is in the background).
    func postGentleNudgeNotification(title: String, body: String) async {
        await postOneShot(prefix: "gentle-nudge", title: title, body: body)
    }

    /// Delivered immediately when a break (or a 20-minute Power Nap) finishes.
    func postRestCompletedNotification(isPowerNap: Bool) async {
        if isPowerNap {
            await postOneShot(prefix: "power-nap-completed", title: "LabForge · 20 分钟午睡结束",
                              body: "刚好重启大脑，喝口水伸个懒腰，准备好了再开下一轮。")
        } else {
            await postOneShot(prefix: "rest-completed", title: "LabForge · 休息结束",
                              body: "准备好了就再来 15 分钟，不急。")
        }
    }

    private func postOneShot(prefix: String, title: String, body: String) async {
        guard Self.isAvailable else { return }
        switch await Self.fetchAuthorizationStatus() {
        case .authorized, .provisional, .ephemeral:
            let identifier = "com.labforge.app.\(prefix).\(UUID().uuidString)"
            try? await Self.addOneShotRequest(identifier: identifier, title: title, body: body)
        default:
            return
        }
    }

    // MARK: - Nonisolated SDK bridges (Sendable-safe across macOS 15+ and newer SDKs)

    private nonisolated static func fetchAuthorizationStatus() async -> UNAuthorizationStatus {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                continuation.resume(returning: settings.authorizationStatus)
            }
        }
    }

    private nonisolated static func hasPendingReminder(identifier: String) async -> Bool {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getPendingNotificationRequests { requests in
                continuation.resume(returning: requests.contains { $0.identifier == identifier })
            }
        }
    }

    private nonisolated static func requestAuthorization() async throws -> Bool {
        try await withCheckedThrowingContinuation { continuation in
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: granted)
                }
            }
        }
    }

    private nonisolated static func addDailyRequest(identifier: String, title: String, body: String,
                                                    hour: Int, minute: Int) async throws {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        var components = DateComponents()
        components.hour = hour
        components.minute = minute
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: true)
        try await add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger))
    }

    private nonisolated static func addOneShotRequest(identifier: String, title: String, body: String) async throws {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        try await add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
    }

    private nonisolated static func add(_ request: UNNotificationRequest) async throws {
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

    /// Chinese explanation for the Settings banner.
    static func description(for status: Status, enabled: Bool, hour: Int, minute: Int) -> String {
        let time = String(format: "%02d:%02d", hour, minute)
        switch status {
        case .unavailable:
            return "当前以裸可执行文件运行（非 .app 包），系统通知不可用。请通过 /Applications/LabForge.app 启动后再开启提醒。"
        case .notDetermined:
            return enabled ? "正在等待通知授权……" : "开启后，LabForge 会在每天 \(time) 温和地提醒你打卡。首次开启时 macOS 会请求通知权限。"
        case .denied:
            return "通知权限已被拒绝。请前往「系统设置 → 通知 → LabForge」允许通知后再试。"
        case .authorized(let scheduled):
            if enabled && scheduled { return "已开启：每天 \(time) 提醒你进入实验室打卡。" }
            if enabled { return "已获通知授权，但提醒尚未排程，请重新切换一次开关。" }
            return "已获通知授权，当前未开启每日提醒。"
        case .error(let message):
            return "设置提醒失败：\(message)"
        }
    }
}
