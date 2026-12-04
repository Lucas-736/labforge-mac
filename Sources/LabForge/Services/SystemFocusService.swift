import AppKit
import Foundation
import LabForgeCore

/// Turns macOS Focus (Do Not Disturb) on / off through Apple's documented `/usr/bin/shortcuts` CLI.
///
/// macOS has no public API to toggle Focus (`INFocusStatusCenter` is read-only), so LabForge runs two
/// tiny user-installed Shortcuts built on Apple's own "设定专注模式" (`is.workflow.actions.dnd.set`) action.
/// No private frameworks, no writes to `~/Library/DoNotDisturb/`, and never a shell: the CLI is launched
/// directly with an argument array (`--` separating option parsing from the shortcut name).
@MainActor
final class SystemFocusService {
    nonisolated static let shortcutsExecutablePath = "/usr/bin/shortcuts"

    nonisolated static var isAvailable: Bool { FileManager.default.isExecutableFile(atPath: shortcutsExecutablePath) }

    enum ShortcutKind: Sendable, Equatable {
        case turnOn, turnOff

        var defaultName: String {
            switch self {
            case .turnOn: return LabSettings.defaultFocusOnShortcutName
            case .turnOff: return LabSettings.defaultFocusOffShortcutName
            }
        }
    }

    enum SystemFocusError: LocalizedError, Equatable, Sendable {
        case cliUnavailable
        case shortcutNotInstalled(String)
        case companionOffShortcutMissing(String)
        case timedOut
        case signingFailed(String)
        case executionFailed(String)

        var errorDescription: String? {
            switch self {
            case .cliUnavailable:
                return "本机找不到 Apple「快捷指令」命令行工具（/usr/bin/shortcuts），需要 macOS 12 及以上。"
            case let .shortcutNotInstalled(name):
                return "快捷指令「\(name)」尚未添加，请先在设置里一键添加或选择已有指令。"
            case let .companionOffShortcutMissing(name):
                return "关闭勿扰指令「\(name)」尚未添加；为避免收工后无法自动恢复通知，请先在设置里一键添加。"
            case .timedOut:
                return "快捷指令运行超时，请在「快捷指令」App 中手动运行一次确认是否需要授权。"
            case let .signingFailed(detail):
                return "生成快捷指令失败：\(detail)"
            case let .executionFailed(detail):
                return "快捷指令运行失败：\(detail)"
            }
        }
    }

    struct CLIOutput: Sendable, Equatable {
        var exitCode: Int32
        var stdout: String
        var stderr: String
        var timedOut: Bool
        var launchError: String?

        var succeeded: Bool { launchError == nil && !timedOut && exitCode == 0 }

        /// First meaningful line of stderr / stdout / launch error, for user-facing messages.
        var briefMessage: String {
            let source = launchError ?? (stderr.isEmpty ? stdout : stderr)
            let line = source.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first { !$0.isEmpty } ?? "退出码 \(exitCode)"
            return line.count > 160 ? String(line.prefix(160)) + "…" : line
        }
    }

    // MARK: Serialized state & test controller

    /// Called on the main actor after each applied automatic request. `isLatest` is `true` when this
    /// outcome satisfies the latest requested automatic state (including coalesced identical requests).
    typealias StateCompletion = @MainActor (_ on: Bool, _ result: Result<Void, SystemFocusError>, _ isLatest: Bool) -> Void
    /// Called on the main actor after a serialized manual test run finishes. `hasPendingAutoTransition`
    /// is `true` if an automatic ON/OFF transition was queued while the test was running and will run next.
    typealias TestCompletion = @MainActor (_ result: Result<Void, SystemFocusError>, _ hasPendingAutoTransition: Bool) -> Void

    private struct DesiredState: Equatable {
        var on: Bool
        var shortcutName: String
        var companionOffShortcutName: String?
    }

    private struct PendingAuto {
        var state: DesiredState
        var completion: StateCompletion
    }

    private struct PendingTest {
        var on: Bool
        var shortcutName: String
        var completion: TestCompletion
    }

    private var pendingAuto: PendingAuto?
    private var pendingTest: PendingTest?
    private var lastAppliedAuto: DesiredState?
    private var workerTask: Task<Void, Never>?
    private var isShutDown = false
    private var lastSignedDirectory: URL?

    /// Requests an automatic focus state. All automatic toggles and manual tests execute strictly
    /// one at a time on the same worker; rapid `ON → OFF → ON` coalesces cleanly and delivers the
    /// final `isLatest == true` result to the latest requester.
    func requestState(on: Bool, shortcutName: String, companionOffShortcutName: String? = nil,
                      completion: @escaping StateCompletion) {
        guard !isShutDown else { return }
        pendingAuto = PendingAuto(
            state: DesiredState(on: on, shortcutName: shortcutName, companionOffShortcutName: companionOffShortcutName),
            completion: completion)
        startWorkerIfNeeded()
    }

    /// Runs a manual Settings test on the SAME serialized worker so it can never interleave out of
    /// order with automatic session start/end transitions.
    func runSerializedTest(on: Bool, shortcutName: String, completion: @escaping TestCompletion) {
        guard !isShutDown else {
            completion(.failure(.executionFailed("应用正在退出")), false)
            return
        }
        pendingTest = PendingTest(on: on, shortcutName: shortcutName, completion: completion)
        startWorkerIfNeeded()
    }

    private func startWorkerIfNeeded() {
        guard workerTask == nil else { return }
        workerTask = Task { [weak self] in
            await self?.drainQueue()
        }
    }

    private func drainQueue() async {
        defer { workerTask = nil }
        while !Task.isCancelled {
            if let test = pendingTest {
                pendingTest = nil
                // A manual test may change Focus externally, so never coalesce away the next auto transition.
                lastAppliedAuto = nil
                let result = await runShortcut(named: test.shortcutName)
                guard !Task.isCancelled else { return }
                test.completion(result, pendingAuto != nil)
                continue
            }
            guard let auto = pendingAuto else { break }
            pendingAuto = nil

            let result: Result<Void, SystemFocusError>
            if auto.state.on, let companionOff = auto.state.companionOffShortcutName {
                result = await runPairedActivate(onName: auto.state.shortcutName, offName: companionOff)
            } else {
                result = await runShortcut(named: auto.state.shortcutName)
            }
            guard !Task.isCancelled else { return }

            var finalCompletion = auto.completion
            if case .success = result {
                lastAppliedAuto = auto.state
                // Coalesce an identical pending automatic request BEFORE checking `pendingAuto == nil`
                // so the caller still receives `isLatest == true` with this successful result.
                if let next = pendingAuto, next.state == lastAppliedAuto {
                    finalCompletion = next.completion
                    pendingAuto = nil
                }
            } else {
                lastAppliedAuto = nil
            }
            // Only a newer automatic request supersedes this automatic result; a queued manual test must not
            // suppress automatic OFF failure cleanup.
            let isLatest = pendingAuto == nil
            finalCompletion(auto.state.on, result, isLatest)
        }
    }

    /// Cancels the worker (terminating any running CLI process) and cleans temp files.
    func shutdown() {
        isShutDown = true
        pendingAuto = nil
        pendingTest = nil
        lastAppliedAuto = nil
        workerTask?.cancel()
        workerTask = nil
        removeLastSignedDirectory()
    }

    // MARK: Shortcuts library

    func fetchInstalledShortcuts() async -> Result<[String], SystemFocusError> {
        guard Self.isAvailable else { return .failure(.cliUnavailable) }
        let output = await Self.runShortcutsCLI(arguments: ["list"], timeoutSeconds: 10)
        if output.timedOut { return .failure(.timedOut) }
        guard output.succeeded else { return .failure(.executionFailed(output.briefMessage)) }
        return .success(Self.parseShortcutList(output.stdout))
    }

    /// Trimmed, non-empty lines with duplicates removed (first occurrence kept).
    nonisolated static func parseShortcutList(_ raw: String) -> [String] {
        var seen = Set<String>()
        return raw.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// Verifies BOTH the ON and companion OFF shortcuts exist before turning Focus ON automatically,
    /// so LabForge never turns Do Not Disturb on without a verified way to turn it back off.
    func runPairedActivate(onName: String, offName: String) async -> Result<Void, SystemFocusError> {
        let onTrimmed = onName.trimmingCharacters(in: .whitespacesAndNewlines)
        let offTrimmed = offName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !onTrimmed.isEmpty else { return .failure(.shortcutNotInstalled("（未命名）")) }
        guard !offTrimmed.isEmpty else { return .failure(.companionOffShortcutMissing("（未命名）")) }
        guard Self.isAvailable else { return .failure(.cliUnavailable) }

        switch await fetchInstalledShortcuts() {
        case let .success(installed):
            guard installed.contains(onTrimmed) else { return .failure(.shortcutNotInstalled(onTrimmed)) }
            guard installed.contains(offTrimmed) else { return .failure(.companionOffShortcutMissing(offTrimmed)) }
        case let .failure(error):
            return .failure(error)
        }
        return await runShortcut(named: onTrimmed)
    }

    func runShortcut(named name: String) async -> Result<Void, SystemFocusError> {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return .failure(.shortcutNotInstalled("（未命名）")) }
        guard Self.isAvailable else { return .failure(.cliUnavailable) }
        // `--` stops `shortcuts run` from treating shortcut names beginning with `-` (e.g. `--help`) as options.
        let output = await Self.runShortcutsCLI(arguments: ["run", "--", name], timeoutSeconds: 10)
        if Task.isCancelled { return .failure(.executionFailed("已取消")) }
        if output.succeeded { return .success(()) }
        if output.timedOut { return .failure(.timedOut) }
        // Distinguish "not installed" from other failures with an authoritative library lookup.
        if case let .success(names) = await fetchInstalledShortcuts(), !names.contains(name) {
            return .failure(.shortcutNotInstalled(name))
        }
        return .failure(.executionFailed(output.briefMessage))
    }

    // MARK: One-click install

    /// Binary plist for a one-action Shortcut using Apple's built-in "设定专注模式" action.
    func buildShortcutPlistData(kind: ShortcutKind) throws -> Data {
        var parameters: [String: Any] = [
            "UUID": UUID().uuidString,
            "Enabled": kind == .turnOn ? 1 : 0,
            "FocusModes": [
                "DisplayString": "Do Not Disturb",
                "Identifier": "com.apple.donotdisturb.mode.default",
            ],
        ]
        if kind == .turnOn { parameters["AssertionType"] = "Turned Off" }
        let workflow: [String: Any] = [
            "WFWorkflowMinimumClientVersion": 900,
            "WFWorkflowMinimumClientVersionString": "900",
            "WFWorkflowClientVersion": "2302.0.4",
            "WFWorkflowIcon": [
                "WFWorkflowIconStartColor": 4_282_601_983,
                "WFWorkflowIconGlyphNumber": kind == .turnOn ? 59771 : 59770,
            ],
            "WFWorkflowImportQuestions": [Any](),
            "WFWorkflowInputContentItemClasses": [Any](),
            "WFWorkflowOutputContentItemClasses": [Any](),
            "WFWorkflowTypes": [Any](),
            "WFWorkflowActions": [[
                "WFWorkflowActionIdentifier": "is.workflow.actions.dnd.set",
                "WFWorkflowActionParameters": parameters,
            ]],
        ]
        return try PropertyListSerialization.data(fromPropertyList: workflow, format: .binary, options: 0)
    }

    /// File name safe for the temp directory (`/` and `:` replaced); blank falls back to the default name.
    nonisolated static func sanitizedFileName(_ name: String, kind: ShortcutKind) -> String {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        return cleaned.isEmpty ? kind.defaultName : cleaned
    }

    /// Generates, signs and opens the shortcut so Shortcuts.app shows its native "添加快捷指令" sheet.
    /// Returns the signed file URL.
    func installShortcut(kind: ShortcutKind, named name: String) async -> Result<URL, SystemFocusError> {
        guard Self.isAvailable else { return .failure(.cliUnavailable) }
        removeLastSignedDirectory()
        let fileName = Self.sanitizedFileName(name, kind: kind)
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("LabForgeShortcuts-\(UUID().uuidString)", isDirectory: true)
        let signedDir = workDir.appendingPathComponent("signed", isDirectory: true)
        let unsignedURL = workDir.appendingPathComponent("unsigned-\(UUID().uuidString).shortcut")
        let signedURL = signedDir.appendingPathComponent("\(fileName).shortcut")
        do {
            try fm.createDirectory(at: signedDir, withIntermediateDirectories: true)
            // Register immediately so `shutdown()` cleans up even if the app quits mid-signing.
            lastSignedDirectory = workDir
            try buildShortcutPlistData(kind: kind).write(to: unsignedURL, options: .atomic)
        } catch {
            removeLastSignedDirectory()
            return .failure(.signingFailed(error.localizedDescription))
        }
        defer { try? fm.removeItem(at: unsignedURL) }

        var lastOutput: CLIOutput?
        for mode in ["anyone", "people-who-know-me"] {
            try? fm.removeItem(at: signedURL)
            let output = await Self.runShortcutsCLI(
                arguments: ["sign", "--mode", mode, "--input", unsignedURL.path, "--output", signedURL.path],
                timeoutSeconds: 30)
            if Task.isCancelled || isShutDown { break }
            if output.succeeded, fm.fileExists(atPath: signedURL.path) {
                guard NSWorkspace.shared.open(signedURL) else {
                    removeLastSignedDirectory()
                    return .failure(.signingFailed("无法打开「快捷指令」App。"))
                }
                return .success(signedURL)
            }
            lastOutput = output
        }
        removeLastSignedDirectory()
        if lastOutput?.timedOut == true { return .failure(.timedOut) }
        return .failure(.signingFailed(lastOutput?.briefMessage ?? "已取消"))
    }

    func openShortcutsApp() {
        guard let url = URL(string: "shortcuts://") else { return }
        NSWorkspace.shared.open(url)
    }

    /// The signed file is kept until the next install / quit so Shortcuts.app has time to import it.
    private func removeLastSignedDirectory() {
        if let dir = lastSignedDirectory { try? FileManager.default.removeItem(at: dir) }
        lastSignedDirectory = nil
    }

    // MARK: Process runner

    /// Runs `/usr/bin/shortcuts` directly (no shell) with stdout / stderr drained concurrently off the
    /// main thread. Uses Foundation's `Process.terminate()` on timeout/cancellation (never raw `kill(pid, ...)`),
    /// eliminating any PID-reuse hazard while still reaping the child cleanly via `terminationHandler`.
    nonisolated static func runShortcutsCLI(arguments: [String], timeoutSeconds: Double) async -> CLIOutput {
        let run = CLIRun(arguments: arguments)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<CLIOutput, Never>) in
                run.start(timeoutSeconds: timeoutSeconds) { continuation.resume(returning: $0) }
            }
        } onCancel: {
            run.cancel()
        }
    }
}

/// Lock-protected state for one CLI invocation; all mutation happens under `lock`.
private final class CLIRun: @unchecked Sendable {
    private let lock = NSLock()
    private let process = Process()
    private let outPipe = Pipe()
    private let errPipe = Pipe()
    private var outData = Data()
    private var errData = Data()
    private var timedOut = false
    private var cancelled = false
    private var launched = false
    private var finished = false

    init(arguments: [String]) {
        process.executableURL = URL(fileURLWithPath: SystemFocusService.shortcutsExecutablePath)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = outPipe
        process.standardError = errPipe
    }

    func start(timeoutSeconds: Double, completion: @escaping @Sendable (SystemFocusService.CLIOutput) -> Void) {
        lock.lock()
        let alreadyCancelled = cancelled
        lock.unlock()
        if alreadyCancelled {
            closeAllPipeHandles()
            completion(.init(exitCode: -1, stdout: "", stderr: "", timedOut: false, launchError: "已取消"))
            return
        }

        let group = DispatchGroup()
        group.enter() // termination
        process.terminationHandler = { [self] _ in
            lock.lock()
            finished = true
            lock.unlock()
            group.leave()
        }
        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            group.leave()
            closeAllPipeHandles()
            completion(.init(exitCode: -1, stdout: "", stderr: "", timedOut: false, launchError: error.localizedDescription))
            return
        }
        lock.lock()
        launched = true
        let cancelAfterLaunch = cancelled
        lock.unlock()
        if cancelAfterLaunch { terminateSafely() }

        for (pipe, isOut) in [(outPipe, true), (errPipe, false)] {
            group.enter()
            DispatchQueue.global(qos: .utility).async { [self] in
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                try? pipe.fileHandleForReading.close()
                lock.lock()
                if isOut { outData = data } else { errData = data }
                lock.unlock()
                group.leave()
            }
        }

        let timeout = timeoutSeconds.isFinite && timeoutSeconds > 0 ? timeoutSeconds : 10
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) { [self] in
            lock.lock()
            let alreadyFinished = finished
            if !alreadyFinished { timedOut = true }
            lock.unlock()
            if !alreadyFinished { terminateSafely() }
        }

        group.notify(queue: .global(qos: .utility)) { [self] in
            lock.lock()
            let output = SystemFocusService.CLIOutput(
                exitCode: process.terminationStatus,
                stdout: String(decoding: outData, as: UTF8.self),
                stderr: String(decoding: errData, as: UTF8.self),
                timedOut: timedOut,
                launchError: cancelled && !timedOut && process.terminationStatus != 0 ? "已取消" : nil)
            lock.unlock()
            completion(output)
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let shouldTerminate = launched
        lock.unlock()
        if shouldTerminate { terminateSafely() }
    }

    /// Signals only via Foundation's `Process.terminate()`, which coordinates internally with process
    /// reaping so an already-exited / recycled PID is never signalled.
    private func terminateSafely() {
        lock.lock()
        defer { lock.unlock() }
        guard !finished, process.isRunning else { return }
        process.terminate()
    }

    private func closeAllPipeHandles() {
        for pipe in [outPipe, errPipe] {
            try? pipe.fileHandleForWriting.close()
            try? pipe.fileHandleForReading.close()
        }
    }
}
