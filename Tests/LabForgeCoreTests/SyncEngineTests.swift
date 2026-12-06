import Foundation
import Testing
@testable import LabForgeCore

/// A simulated device syncing through a shared folder.
private struct Device {
    var identity: SyncDeviceIdentity
    var data: LabStoreData
    var state = SyncState()
    let engine: SharedFolderSyncEngine

    init(_ id: String, platform: SyncPlatform, data: LabStoreData = LabStoreData()) {
        identity = SyncDeviceIdentity(deviceID: id, deviceName: id, platform: platform)
        self.data = data
        engine = SharedFolderSyncEngine(syncStateURL: tempStoreURL().deletingLastPathComponent()
            .appendingPathComponent("sync-state.json"))
    }

    /// A user edit, recorded by the diff tracker.
    mutating func edit(at now: Date, _ change: (inout LabStoreData) -> Void) {
        let previous = data
        change(&data)
        SyncDiffTracker.recordDiff(previous: previous, current: data, into: &state, at: now)
    }

    @discardableResult
    mutating func sync(_ folder: URL, at now: Date) throws -> SyncOutcome {
        let outcome = try engine.synchronize(folderURL: folder, device: identity, localData: data, localState: state, now: now)
        data = outcome.mergedData
        state = outcome.mergedState
        return outcome
    }
}

private func tempFolder() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("LabForgeSync-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Mac and iPhone that have both completed one sync round with shared `data`.
private func pairedDevices(_ data: LabStoreData, folder: URL, at now: Date) throws -> (Device, Device) {
    var mac = Device("MAC-1", platform: .macOS, data: data)
    var phone = Device("IPHONE-1", platform: .iOS)
    try mac.sync(folder, at: now)
    try phone.sync(folder, at: now.addingTimeInterval(1))
    try mac.sync(folder, at: now.addingTimeInterval(2))
    return (mac, phone)
}

@Suite struct SyncEngineTests {
    // MARK: Models

    @Test func settingsSnapshotAppliesOnlySharedFields() {
        let source = LabSettings(appearanceMode: .dark, dailyTargetHours: 6, launchAtLogin: true,
                                 researcherName: " 黄泽 ", labName: "张元课题组", researchFocus: "肿瘤免疫",
                                 weeklyTargetHours: 30, hideDockIcon: false, defaultFocusMinutes: 45,
                                 maxSessionHours: 10, shutdownEnabled: true, shutdownHour: 21,
                                 icsSubscriptions: [CalendarSubscription(name: "课表", urlString: "webcal://example.com/a.ics")])
        let snapshot = SyncedSettingsSnapshot(from: source)
        #expect(snapshot.researcherName == "黄泽")
        let local = LabSettings(appearanceMode: .system, reminderEnabled: true, reminderHour: 7, launchAtLogin: false,
                                menuBarStyle: .iconOnly, soundName: "Pop", hideDockIcon: true,
                                focusGuardEnabled: true, distractionAppBundleIDs: ["com.x"],
                                calendarIntegrationEnabled: true, selectedCalendarIDs: ["cal-1"],
                                defaultWriteCalendarID: "cal-1", autoSystemFocusEnabled: true)
        let applied = snapshot.applying(to: local)
        #expect(SyncedSettingsSnapshot(from: applied) == snapshot)
        #expect(applied.appearanceMode == .system)
        #expect(applied.launchAtLogin == false)
        #expect(applied.hideDockIcon == true)
        #expect(applied.menuBarStyle == .iconOnly)
        #expect(applied.soundName == "Pop")
        #expect(applied.reminderEnabled && applied.reminderHour == 7)
        #expect(applied.focusGuardEnabled && applied.distractionAppBundleIDs == ["com.x"])
        #expect(applied.calendarIntegrationEnabled && applied.selectedCalendarIDs == ["cal-1"])
        #expect(applied.defaultWriteCalendarID == "cal-1")
        #expect(applied.autoSystemFocusEnabled)
        #expect(applied.icsSubscriptions.first?.urlString == "https://example.com/a.ics")
    }

    @Test func syncStateCodableRoundTripAndResilience() throws {
        let id = UUID()
        let state = SyncState(
            tombstones: SyncTombstones(sessions: [id: d(2026, 3, 1)], dailyReflections: ["2026-03-01": d(2026, 3, 2)],
                                       icsSubscriptions: [id: d(2026, 3, 3)]),
            dailyGoalUpdatedAt: ["2026-03-01": d(2026, 3, 1, 8)],
            manualEventUpdatedAt: ["e1": d(2026, 3, 1, 9)],
            sparkNoteUpdatedAt: [id: d(2026, 3, 1, 10)],
            sharedSettingsUpdatedAt: d(2026, 3, 1, 11),
            lastModifiedAt: d(2026, 3, 1, 12))
        let raw = try LabPersistenceStore.makeEncoder().encode(state)
        let json = String(decoding: raw, as: UTF8.self)
        #expect(json.contains("\"\(id.uuidString)\""))
        #expect(try LabPersistenceStore.makeDecoder().decode(SyncState.self, from: raw) == state)

        let partial = Data(#"{"tombstones":{"sessions":{"not-a-uuid":"2026-01-01T00:00:00Z","\#(id.uuidString)":"bad"}},"sharedSettingsUpdatedAt":42}"#.utf8)
        let decoded = try LabPersistenceStore.makeDecoder().decode(SyncState.self, from: partial)
        #expect(decoded == SyncState())
        #expect(try LabPersistenceStore.makeDecoder().decode(SyncState.self, from: Data("{}".utf8)) == SyncState())
    }

    @Test func envelopeRoundTripKeepsRecordsDecodable() throws {
        let data = LabStoreData(sessions: [session(d(2026, 2, 1, 9), d(2026, 2, 1, 10), goal: "PCR")],
                                dailyGoals: ["2026-02-01": "跑胶"])
        let envelope = LabSyncEnvelope(device: SyncDeviceIdentity(deviceID: "A", deviceName: "Mac", platform: .macOS),
                                       exportedAt: d(2026, 2, 1, 12), data: data, syncState: SyncState())
        let raw = try envelope.encodedJSON()
        #expect(try LabSyncEnvelope.decode(from: raw) == envelope)
        // The embedded `data` uses the same ISO 8601 date strings as records.json.
        let object = try JSONSerialization.jsonObject(with: raw) as? [String: Any]
        let embedded = try JSONSerialization.data(withJSONObject: object?["data"] as Any)
        #expect(try LabPersistenceStore(fileURL: tempStoreURL()).decodeImportedJSON(embedded) == data)
    }

    @Test func storeSchemaUnchanged() {
        #expect(LabStoreData() == LabStoreData())
        #expect(LabStoreData.CodingKeys.allCases.count == 8)
    }

    @Test func sanitizedDeviceIDPreventsPathTraversal() {
        #expect(SharedFolderSyncEngine.sanitizedDeviceID("../../etc/passwd") == "etcpasswd")
        #expect(SharedFolderSyncEngine.sanitizedDeviceID("ABC-123_x y") == "ABC-123xy")
        #expect(SharedFolderSyncEngine.sanitizedDeviceID("/../") == "device")
        #expect(SharedFolderSyncEngine.sanitizedDeviceID("研究机") == "device")
        #expect(SharedFolderSyncEngine.sanitizedDeviceID(String(repeating: "a", count: 200)).count == 64)
    }

    // MARK: Diff tracker & bootstrap

    @Test func diffTrackerRecordsDeletionsAndEdits() {
        let s = session(d(2026, 4, 1, 9), d(2026, 4, 1, 10))
        let note = SparkNote(text: "想法", createdAt: d(2026, 4, 1, 9))
        let event = HardEvent(id: "e1", title: "组会", startTime: d(2026, 4, 2, 14), endTime: d(2026, 4, 2, 15))
        let sub = CalendarSubscription(urlString: "https://example.com/c.ics")
        var settings = LabSettings()
        settings.icsSubscriptions = [sub]
        let before = LabStoreData(sessions: [s], dailyGoals: ["2026-04-01": "PCR", "2026-04-02": "WB"], settings: settings,
                                  dailyReflections: ["2026-04-01": DailyReflection(dateKey: "2026-04-01", morningIntention: "x")],
                                  sparkNotes: [note], manualEvents: [event])
        var after = before
        after.sessions = []
        after.dailyGoals["2026-04-01"] = "   "
        after.dailyGoals["2026-04-02"] = nil
        after.dailyGoals["2026-04-03"] = "新目标"
        after.dailyReflections = [:]
        after.sparkNotes[0].isResolved = true
        after.manualEvents = []
        after.settings.icsSubscriptions = []
        let now = d(2026, 4, 3, 8)
        var state = SyncState()
        SyncDiffTracker.recordDiff(previous: before, current: after, into: &state, at: now)
        #expect(state.tombstones.sessions[s.id] == now)
        #expect(state.tombstones.dailyReflections["2026-04-01"] == now)
        #expect(state.tombstones.manualEvents["e1"] == now)
        #expect(state.tombstones.icsSubscriptions[sub.id] == now)
        #expect(state.sparkNoteUpdatedAt[note.id] == now)
        #expect(state.dailyGoalUpdatedAt == ["2026-04-01": now, "2026-04-02": now, "2026-04-03": now])
        // Deleting only an ICS subscription tracks per-subscription tombstones without bumping non-ICS settings stamp.
        #expect(state.sharedSettingsUpdatedAt == nil)
        #expect(state.lastModifiedAt == now)

        // Editing a non-ICS shared setting bumps `sharedSettingsUpdatedAt`.
        var renamed = after
        renamed.settings.researcherName = "黄泽"
        SyncDiffTracker.recordDiff(previous: after, current: renamed, into: &state, at: now.addingTimeInterval(30))
        #expect(state.sharedSettingsUpdatedAt == now.addingTimeInterval(30))

        // Re-adding clears the local tombstone.
        SyncDiffTracker.recordDiff(previous: after, current: before, into: &state, at: now.addingTimeInterval(60))
        #expect(state.tombstones.sessions[s.id] == nil)
        #expect(state.tombstones.icsSubscriptions[sub.id] == nil)
        #expect(state.icsSubscriptionUpdatedAt[sub.id] == now.addingTimeInterval(60))

        // No change → state untouched.
        let frozen = state
        SyncDiffTracker.recordDiff(previous: before, current: before, into: &state, at: now.addingTimeInterval(120))
        #expect(state == frozen)
    }

    @Test func bootstrapKeepsFreshDeviceSettingsUnstamped() {
        let now = d(2026, 5, 1)
        let fresh = SyncDiffTracker.bootstrapState(for: LabStoreData(settings: LabSettings(appearanceMode: .dark, hideDockIcon: false)),
                                                   existing: SyncState(), at: now)
        #expect(fresh.sharedSettingsUpdatedAt == nil)

        let note = SparkNote(text: "n", createdAt: d(2026, 4, 1), isResolved: true, resolvedAt: d(2026, 4, 2))
        let event = HardEvent(id: "e", title: "课", startTime: d(2026, 4, 3, 8), endTime: d(2026, 4, 3, 9))
        let rich = LabStoreData(dailyGoals: ["2026-04-01": "PCR", "2026-04-02": " "], settings: LabSettings(researcherName: "黄泽"),
                                sparkNotes: [note], manualEvents: [event])
        let state = SyncDiffTracker.bootstrapState(for: rich, existing: SyncState(), at: now)
        #expect(state.sharedSettingsUpdatedAt == now)
        #expect(state.sparkNoteUpdatedAt[note.id] == d(2026, 4, 2))
        #expect(state.manualEventUpdatedAt["e"] == d(2026, 4, 3, 8))
        #expect(state.dailyGoalUpdatedAt == ["2026-04-01": now])
        // Idempotent.
        #expect(SyncDiffTracker.bootstrapState(for: rich, existing: state, at: now.addingTimeInterval(999)) == state)
    }

    // MARK: First sync

    @Test func firstSyncMacHistoryToBrandNewPhone() throws {
        let folder = tempFolder()
        var macSettings = LabSettings(appearanceMode: .light, dailyTargetHours: 5, researcherName: "黄泽", labName: "张元课题组",
                                      weeklyTargetHours: 25, hideDockIcon: false, defaultFocusMinutes: 25)
        macSettings.icsSubscriptions = [CalendarSubscription(name: "课表", urlString: "https://example.com/t.ics")]
        let task = TaskItem(title: "写综述", substeps: [TaskSubstep(title: "第一节")], createdAt: d(2026, 6, 1))
        let macData = LabStoreData(
            sessions: [session(d(2026, 6, 1, 9), d(2026, 6, 1, 12), goal: "PCR"), session(d(2026, 6, 2, 9), d(2026, 6, 2, 11))],
            dailyGoals: ["2026-06-01": "完成 PCR"], settings: macSettings, tasks: [task],
            dailyReflections: ["2026-06-01": DailyReflection(dateKey: "2026-06-01", eveningReview: "顺利", updatedAt: d(2026, 6, 1, 22))],
            sparkNotes: [SparkNote(text: "查 CAR-T 文献", createdAt: d(2026, 6, 1, 10))],
            manualEvents: [HardEvent(id: "m1", title: "组会", startTime: d(2026, 6, 3, 14), endTime: d(2026, 6, 3, 15))])
        var mac = Device("MAC-1", platform: .macOS, data: macData)
        var phone = Device("IPHONE-1", platform: .iOS, data: LabStoreData(settings: LabSettings(appearanceMode: .dark)))

        let macFirst = try mac.sync(folder, at: d(2026, 6, 5, 8))
        #expect(macFirst.didWriteDeviceFile)
        #expect(!macFirst.didChangeLocalData)
        #expect(macFirst.peers.isEmpty)

        let phoneFirst = try phone.sync(folder, at: d(2026, 6, 5, 8, 1))
        #expect(phoneFirst.didChangeLocalData)
        #expect(phoneFirst.peers.map(\.id) == ["MAC-1"])
        #expect(phone.data.sessions == mac.data.sessions)
        #expect(phone.data.tasks == mac.data.tasks)
        #expect(phone.data.dailyGoals == mac.data.dailyGoals)
        #expect(phone.data.dailyReflections == mac.data.dailyReflections)
        #expect(phone.data.sparkNotes == mac.data.sparkNotes)
        #expect(phone.data.manualEvents == mac.data.manualEvents)
        #expect(SyncedSettingsSnapshot(from: phone.data.settings) == SyncedSettingsSnapshot(from: macSettings))
        #expect(phone.data.settings.appearanceMode == .dark)
        #expect(phone.data.settings.hideDockIcon == true)

        // The fresh phone's defaults never overwrite the Mac's profile.
        let macSecond = try mac.sync(folder, at: d(2026, 6, 5, 8, 2))
        #expect(!macSecond.didChangeLocalData)
        #expect(mac.data.settings == macSettings)
    }

    // MARK: Concurrent edits

    @Test func concurrentEditsOnTwoDevicesConverge() throws {
        let folder = tempFolder()
        let taskID = UUID(), noteID = UUID()
        let base = LabStoreData(
            settings: LabSettings(researcherName: "黄泽"),
            tasks: [TaskItem(id: taskID, title: "流式分析", substeps: [TaskSubstep(title: "设门"), TaskSubstep(title: "导出")],
                             createdAt: d(2026, 7, 1))],
            dailyReflections: ["2026-07-01": DailyReflection(dateKey: "2026-07-01", morningIntention: "早", updatedAt: d(2026, 7, 1, 8))],
            sparkNotes: [SparkNote(id: noteID, text: "idea", createdAt: d(2026, 7, 1, 9))],
            manualEvents: [HardEvent(id: "ev", title: "仪器预约", startTime: d(2026, 7, 3, 9), endTime: d(2026, 7, 3, 10))])
        var (mac, phone) = try pairedDevices(base, folder: folder, at: d(2026, 7, 1, 12))

        let macSession = session(d(2026, 7, 2, 9), d(2026, 7, 2, 10), goal: "Mac 实验")
        mac.edit(at: d(2026, 7, 2, 10)) { data in
            data.sessions.append(macSession)
            data.tasks[0].title = "流式分析（Mac 改名）"
            data.tasks[0].updatedAt = d(2026, 7, 2, 10)
            data.dailyGoals["2026-07-02"] = "Mac 目标"
            data.dailyReflections["2026-07-01"]?.eveningReview = "Mac 复盘"
            data.dailyReflections["2026-07-01"]?.updatedAt = d(2026, 7, 2, 10)
            data.sparkNotes[0].isResolved = true
            data.sparkNotes[0].resolvedAt = d(2026, 7, 2, 11)
            data.settings.researcherName = "黄泽（Mac）"
        }
        mac.edit(at: d(2026, 7, 2, 11)) { $0.sparkNotes[0].text = "idea（已处理）" }

        let phoneSession = session(d(2026, 7, 2, 14), d(2026, 7, 2, 15), goal: "iPhone 记录")
        phone.edit(at: d(2026, 7, 2, 15)) { data in
            data.sessions.append(phoneSession)
            data.tasks[0].substeps[0].isCompleted = true
            data.tasks[0].updatedAt = d(2026, 7, 2, 15)
            data.dailyGoals["2026-07-03"] = "iPhone 目标"
            data.dailyReflections["2026-07-01"]?.eveningReview = "iPhone 复盘"
            data.dailyReflections["2026-07-01"]?.updatedAt = d(2026, 7, 2, 9)
            data.sparkNotes[0].text = "idea（iPhone 后编辑）"
            data.manualEvents[0].title = "仪器预约（改到 B 室）"
        }

        try mac.sync(folder, at: d(2026, 7, 2, 16))
        try phone.sync(folder, at: d(2026, 7, 2, 16, 1))
        try mac.sync(folder, at: d(2026, 7, 2, 16, 2))

        for device in [mac, phone] {
            #expect(Set(device.data.sessions.map(\.id)) == [macSession.id, phoneSession.id])
            // Newest task edit wins, including substep progress.
            #expect(device.data.tasks.first?.substeps.first?.isCompleted == true)
            #expect(device.data.tasks.first?.title == "流式分析")
            #expect(device.data.dailyGoals == ["2026-07-02": "Mac 目标", "2026-07-03": "iPhone 目标"])
            #expect(device.data.dailyReflections["2026-07-01"]?.eveningReview == "Mac 复盘")
            // Last writer wins: the phone's later text edit (15:00) beats the Mac's resolve + edit (11:00).
            #expect(device.data.sparkNotes.first?.text == "idea（iPhone 后编辑）")
            #expect(device.data.manualEvents.first?.title == "仪器预约（改到 B 室）")
            #expect(device.data.settings.researcherName == "黄泽（Mac）")
        }
        #expect(mac.data.sparkNotes == phone.data.sparkNotes)
        #expect(mac.data == phone.data)
    }

    @Test func sparkNoteResolutionBeatsUnresolvedAtSameTime() {
        let id = UUID()
        let t = d(2026, 7, 5, 9)
        let local = LabStoreData(sparkNotes: [SparkNote(id: id, text: "a", createdAt: t)])
        let remote = LabSyncEnvelope(device: SyncDeviceIdentity(deviceID: "B", deviceName: "B", platform: .iOS), exportedAt: t,
                                     data: LabStoreData(sparkNotes: [SparkNote(id: id, text: "a", createdAt: t, isResolved: true, resolvedAt: t)]),
                                     syncState: SyncState())
        let merged = SyncMergeEngine.merge(localData: local, localState: SyncState(), remotes: [remote], now: t)
        #expect(merged.data.sparkNotes.first?.isResolved == true)
    }

    @Test func dailyGoalWithoutTimestampsPrefersNonEmpty() {
        let t = d(2026, 7, 5)
        let local = LabStoreData(dailyGoals: ["2026-07-05": " "])
        let remote = LabSyncEnvelope(device: SyncDeviceIdentity(deviceID: "B", deviceName: "B", platform: .iOS), exportedAt: t,
                                     data: LabStoreData(dailyGoals: ["2026-07-05": "WB"]), syncState: SyncState())
        let merged = SyncMergeEngine.merge(localData: local, localState: SyncState(), remotes: [remote], now: t)
        #expect(merged.data.dailyGoals == ["2026-07-05": "WB"])
    }

    // MARK: Deletions

    @Test func deletionsPropagateInsteadOfResurrecting() throws {
        let folder = tempFolder()
        let s = session(d(2026, 8, 1, 9), d(2026, 8, 1, 10))
        let task = TaskItem(title: "删除我", createdAt: d(2026, 8, 1))
        let note = SparkNote(text: "删", createdAt: d(2026, 8, 1, 9))
        let sub = CalendarSubscription(name: "旧课表", urlString: "https://example.com/old.ics")
        let keepSub = CalendarSubscription(name: "新课表", urlString: "https://example.com/new.ics")
        var settings = LabSettings(researcherName: "黄泽")
        settings.icsSubscriptions = [sub, keepSub]
        let base = LabStoreData(
            sessions: [s], dailyGoals: ["2026-08-01": "PCR"], settings: settings, tasks: [task],
            dailyReflections: ["2026-08-01": DailyReflection(dateKey: "2026-08-01", eveningReview: "r", updatedAt: d(2026, 8, 1, 22))],
            sparkNotes: [note],
            manualEvents: [HardEvent(id: "m", title: "课", startTime: d(2026, 8, 2, 8), endTime: d(2026, 8, 2, 9))])
        var (mac, phone) = try pairedDevices(base, folder: folder, at: d(2026, 8, 2, 12))
        #expect(phone.data.sessions.count == 1)

        mac.edit(at: d(2026, 8, 3, 9)) { data in
            data.sessions = []
            data.tasks = []
            data.sparkNotes = []
            data.dailyReflections = [:]
            data.manualEvents = []
            data.dailyGoals["2026-08-01"] = nil
            data.settings.icsSubscriptions = [keepSub]
        }
        try mac.sync(folder, at: d(2026, 8, 3, 10))
        try phone.sync(folder, at: d(2026, 8, 3, 11))
        try mac.sync(folder, at: d(2026, 8, 3, 12))

        for device in [mac, phone] {
            #expect(device.data.sessions.isEmpty)
            #expect(device.data.tasks.isEmpty)
            #expect(device.data.sparkNotes.isEmpty)
            #expect(device.data.dailyReflections.isEmpty)
            #expect(device.data.manualEvents.isEmpty)
            #expect(device.data.dailyGoals.isEmpty)
            #expect(device.data.settings.icsSubscriptions.map(\.id) == [keepSub.id])
        }
        #expect(phone.state.tombstones.sessions[s.id] == d(2026, 8, 3, 9))
    }

    @Test func newerUpdateBeatsOlderTombstone() throws {
        let folder = tempFolder()
        let s = session(d(2026, 8, 10, 9), d(2026, 8, 10, 10), goal: "原始")
        let task = TaskItem(title: "任务", createdAt: d(2026, 8, 10))
        var (mac, phone) = try pairedDevices(LabStoreData(sessions: [s], tasks: [task]), folder: folder, at: d(2026, 8, 10, 12))

        // Mac deletes first, phone edits later (before seeing the deletion).
        mac.edit(at: d(2026, 8, 11, 9)) { $0.sessions = []; $0.tasks = [] }
        phone.edit(at: d(2026, 8, 11, 10)) { data in
            data.sessions[0].notes = "补充备注"
            data.sessions[0].updatedAt = d(2026, 8, 11, 10)
        }
        try mac.sync(folder, at: d(2026, 8, 11, 11))
        try phone.sync(folder, at: d(2026, 8, 11, 12))
        try mac.sync(folder, at: d(2026, 8, 11, 13))

        for device in [mac, phone] {
            #expect(device.data.sessions.map(\.notes) == ["补充备注"])
            #expect(device.data.tasks.isEmpty)
            #expect(device.state.tombstones.sessions[s.id] == nil)
        }

        // Re-adding a deleted task with a newer updatedAt restores it everywhere.
        var revived = task
        revived.updatedAt = d(2026, 8, 12)
        phone.edit(at: d(2026, 8, 12)) { $0.tasks = [revived] }
        try phone.sync(folder, at: d(2026, 8, 12, 1))
        try mac.sync(folder, at: d(2026, 8, 12, 2))
        #expect(mac.data.tasks.map(\.id) == [task.id])
    }

    @Test func clearingDailyGoalPropagates() throws {
        let folder = tempFolder()
        var (mac, phone) = try pairedDevices(LabStoreData(dailyGoals: ["2026-08-20": "跑胶"]), folder: folder, at: d(2026, 8, 20, 8))
        #expect(phone.data.dailyGoals["2026-08-20"] == "跑胶")
        phone.edit(at: d(2026, 8, 20, 9)) { $0.dailyGoals["2026-08-20"] = "  " }
        try phone.sync(folder, at: d(2026, 8, 20, 10))
        try mac.sync(folder, at: d(2026, 8, 20, 11))
        #expect(mac.data.dailyGoals["2026-08-20"] == nil)
        try phone.sync(folder, at: d(2026, 8, 20, 12))
        #expect(phone.data.dailyGoals["2026-08-20"] == nil)
    }

    // MARK: Device-local settings

    @Test func deviceLocalSettingsStayIndependent() throws {
        let folder = tempFolder()
        var macSettings = LabSettings(appearanceMode: .dark, launchAtLogin: true, researcherName: "黄泽", hideDockIcon: false,
                                      calendarIntegrationEnabled: true, selectedCalendarIDs: ["mac-cal"], autoSystemFocusEnabled: true)
        macSettings.icsSubscriptions = [CalendarSubscription(urlString: "https://example.com/a.ics")]
        var (mac, phone) = try pairedDevices(LabStoreData(settings: macSettings), folder: folder, at: d(2026, 9, 1))

        #expect(phone.data.settings.researcherName == "黄泽")
        #expect(phone.data.settings.icsSubscriptions.count == 1)
        #expect(phone.data.settings.appearanceMode == .light)
        #expect(phone.data.settings.launchAtLogin == false)
        #expect(phone.data.settings.hideDockIcon == true)
        #expect(phone.data.settings.selectedCalendarIDs.isEmpty)
        #expect(phone.data.settings.autoSystemFocusEnabled == false)

        phone.edit(at: d(2026, 9, 2)) { data in
            data.settings.appearanceMode = .system
            data.settings.selectedCalendarIDs = ["phone-cal"]
            data.settings.dailyTargetHours = 6
            data.settings.icsSubscriptions.append(CalendarSubscription(urlString: "https://example.com/b.ics"))
        }
        try phone.sync(folder, at: d(2026, 9, 2, 1))
        try mac.sync(folder, at: d(2026, 9, 2, 2))

        #expect(mac.data.settings.dailyTargetHours == 6)
        #expect(mac.data.settings.icsSubscriptions.count == 2)
        #expect(mac.data.settings.appearanceMode == .dark)
        #expect(mac.data.settings.launchAtLogin)
        #expect(mac.data.settings.hideDockIcon == false)
        #expect(mac.data.settings.selectedCalendarIDs == ["mac-cal"])
        #expect(mac.data.settings.autoSystemFocusEnabled)
        #expect(phone.data.settings.selectedCalendarIDs == ["phone-cal"])
    }

    @Test func subscriptionAddedOnOneDeviceSurvivesOtherDeviceNewerSettingsEdit() throws {
        let folder = tempFolder()
        var (mac, phone) = try pairedDevices(LabStoreData(settings: LabSettings(researcherName: "黄泽")), folder: folder, at: d(2026, 9, 5))
        let added = CalendarSubscription(urlString: "https://example.com/new.ics")
        phone.edit(at: d(2026, 9, 6, 8)) { $0.settings.icsSubscriptions = [added] }
        mac.edit(at: d(2026, 9, 6, 9)) { $0.settings.labName = "张元课题组" }
        try phone.sync(folder, at: d(2026, 9, 6, 10))
        try mac.sync(folder, at: d(2026, 9, 6, 11))
        try phone.sync(folder, at: d(2026, 9, 6, 12))
        for device in [mac, phone] {
            #expect(device.data.settings.labName == "张元课题组")
            #expect(device.data.settings.icsSubscriptions.map(\.id) == [added.id])
        }
    }

    // MARK: Active session handoff

    @Test func activeSessionHandoffBetweenDevices() throws {
        let folder = tempFolder()
        var mac = Device("MAC-1", platform: .macOS)
        var phone = Device("IPHONE-1", platform: .iOS)
        try mac.sync(folder, at: d(2026, 10, 1, 8))
        try phone.sync(folder, at: d(2026, 10, 1, 8, 1))

        let running = session(d(2026, 10, 1, 9), nil, goal: "细胞传代")
        mac.edit(at: d(2026, 10, 1, 9)) { $0.sessions.append(running) }
        try mac.sync(folder, at: d(2026, 10, 1, 9, 1))
        try phone.sync(folder, at: d(2026, 10, 1, 9, 2))
        #expect(phone.data.activeSession?.id == running.id)

        phone.edit(at: d(2026, 10, 1, 11)) { data in
            data.sessions[0].endTime = d(2026, 10, 1, 11)
            data.sessions[0].updatedAt = d(2026, 10, 1, 11)
        }
        try phone.sync(folder, at: d(2026, 10, 1, 11, 1))
        let macOutcome = try mac.sync(folder, at: d(2026, 10, 1, 11, 2))
        #expect(macOutcome.didChangeLocalData)
        #expect(mac.data.activeSession == nil)
        #expect(mac.data.sessions.first?.endTime == d(2026, 10, 1, 11))
    }

    @Test func twoActiveSessionsNormalizeToNewest() {
        let t = d(2026, 10, 2, 12)
        let older = session(d(2026, 10, 2, 9), nil, updatedAt: d(2026, 10, 2, 10))
        let newer = session(d(2026, 10, 2, 11), nil)
        let remote = LabSyncEnvelope(device: SyncDeviceIdentity(deviceID: "B", deviceName: "B", platform: .iOS), exportedAt: t,
                                     data: LabStoreData(sessions: [newer]), syncState: SyncState())
        let merged = SyncMergeEngine.merge(localData: LabStoreData(sessions: [older]), localState: SyncState(), remotes: [remote], now: t)
        #expect(merged.data.activeSession?.id == newer.id)
        #expect(merged.data.sessions.filter(\.isActive).count == 1)
        #expect(merged.data.sessions.first { $0.id == older.id }?.endTime == d(2026, 10, 2, 10))
    }

    @Test func dailyFocusCapEnforcedAfterMerge() {
        let t = d(2026, 10, 3)
        func core(_ i: Int) -> TaskItem {
            TaskItem(title: "核心\(i)", plannedDateKey: "2026-10-03", isDailyFocus: true, createdAt: d(2026, 10, 3, i))
        }
        let remote = LabSyncEnvelope(device: SyncDeviceIdentity(deviceID: "B", deviceName: "B", platform: .iOS), exportedAt: t,
                                     data: LabStoreData(tasks: [core(3), core(4)]), syncState: SyncState())
        let merged = SyncMergeEngine.merge(localData: LabStoreData(tasks: [core(1), core(2)]), localState: SyncState(),
                                           remotes: [remote], now: t)
        #expect(merged.data.tasks.count == 4)
        #expect(merged.data.tasks.filter(\.isDailyFocus).count == 3)
    }

    // MARK: Regression tests for Codex Stage D findings

    @Test func icsDeletionSurvivesPeerProfileEdit() throws {
        let folder = tempFolder()
        let sub = CalendarSubscription(name: "课表", urlString: "https://example.com/timetable.ics")
        var settings = LabSettings(researcherName: "黄泽")
        settings.icsSubscriptions = [sub]
        var (mac, phone) = try pairedDevices(LabStoreData(settings: settings), folder: folder, at: d(2026, 9, 10, 8))

        // Mac deletes the ICS subscription first; Phone later edits only the researcher profile.
        mac.edit(at: d(2026, 9, 10, 9)) { $0.settings.icsSubscriptions = [] }
        phone.edit(at: d(2026, 9, 10, 11)) { $0.settings.labName = "神经科学实验室" }

        try mac.sync(folder, at: d(2026, 9, 10, 12))
        try phone.sync(folder, at: d(2026, 9, 10, 12, 1))
        try mac.sync(folder, at: d(2026, 9, 10, 12, 2))

        for device in [mac, phone] {
            #expect(device.data.settings.icsSubscriptions.isEmpty)
            #expect(device.data.settings.labName == "神经科学实验室")
            #expect(device.state.tombstones.icsSubscriptions[sub.id] == d(2026, 9, 10, 9))
        }
    }

    @Test func equalTimestampConflictsConvergeSymmetrically() throws {
        let folder = tempFolder()
        let sid = UUID(), tid = UUID()
        let sameTime = d(2026, 9, 15, 10, 0)
        var mac = Device("MAC-1", platform: .macOS)
        var phone = Device("IPHONE-1", platform: .iOS)

        mac.edit(at: sameTime) { data in
            data.sessions = [LabSession(id: sid, startTime: d(2026, 9, 15, 9), endTime: d(2026, 9, 15, 10),
                                        notes: "Mac 版本", updatedAt: sameTime)]
            data.tasks = [TaskItem(id: tid, title: "Mac 任务", createdAt: sameTime, updatedAt: sameTime)]
            data.dailyGoals["2026-09-15"] = "Mac 目标"
            data.settings.researcherName = "Mac 署名"
        }
        phone.edit(at: sameTime) { data in
            data.sessions = [LabSession(id: sid, startTime: d(2026, 9, 15, 9), endTime: d(2026, 9, 15, 10),
                                        notes: "iPhone 版本", updatedAt: sameTime)]
            data.tasks = [TaskItem(id: tid, title: "iPhone 任务", createdAt: sameTime, updatedAt: sameTime)]
            data.dailyGoals["2026-09-15"] = "iPhone 目标"
            data.settings.researcherName = "iPhone 署名"
        }

        try mac.sync(folder, at: d(2026, 9, 15, 11))
        try phone.sync(folder, at: d(2026, 9, 15, 11, 1))
        try mac.sync(folder, at: d(2026, 9, 15, 11, 2))

        // Both devices must converge to the exact same winning values despite identical timestamps.
        #expect(mac.data.sessions == phone.data.sessions)
        #expect(mac.data.tasks == phone.data.tasks)
        #expect(mac.data.dailyGoals == phone.data.dailyGoals)
        #expect(mac.data.settings.researcherName == phone.data.settings.researcherName)
    }

    @Test func oldPeerSnapshotAfter181DaysDoesNotResurrectDeletedSession() throws {
        let folder = tempFolder()
        let s = session(d(2026, 1, 1, 9), d(2026, 1, 1, 10))
        var (mac, phone) = try pairedDevices(LabStoreData(sessions: [s], dailyGoals: ["2026-01-01": "旧目标"]),
                                             folder: folder, at: d(2026, 1, 1, 12))
        // Phone stays offline while Mac deletes the session and clears the goal.
        mac.edit(at: d(2026, 1, 2, 9)) {
            $0.sessions = []
            $0.dailyGoals["2026-01-01"] = nil
        }
        try mac.sync(folder, at: d(2026, 1, 2, 10))

        // 181+ days later, Phone's Day 0 snapshot is still in `devices/`. Multiple sync rounds must NOT resurrect.
        let day181 = d(2026, 1, 2, 10).addingTimeInterval(181 * 86_400)
        try mac.sync(folder, at: day181)
        try mac.sync(folder, at: day181.addingTimeInterval(60))
        #expect(mac.data.sessions.isEmpty)
        #expect(mac.data.dailyGoals.isEmpty)

        // When Phone finally reconnects after 181+ days, deletion propagates to Phone too.
        try phone.sync(folder, at: day181.addingTimeInterval(120))
        #expect(phone.data.sessions.isEmpty)
        #expect(phone.data.dailyGoals.isEmpty)

        // Explicit manual pruning API still works when invoked directly.
        var state = mac.state
        SyncDiffTracker.pruneTombstones(in: &state, olderThan: day181)
        #expect(state.tombstones.isEmpty)
    }

    @Test func deviceLocalSettingsAreRedactedFromSharedEnvelope() throws {
        let folder = tempFolder()
        let localOnlySettings = LabSettings(
            appearanceMode: .dark,
            launchAtLogin: true,
            researcherName: "黄泽",
            hideDockIcon: false,
            focusGuardEnabled: true,
            distractionAppBundleIDs: ["com.tencent.xinWeChat"],
            calendarIntegrationEnabled: true,
            selectedCalendarIDs: ["MAC-PRIVATE-CAL-ID"],
            defaultWriteCalendarID: "MAC-WRITE-CAL-ID",
            autoSystemFocusEnabled: true,
            focusOnShortcutName: "MyPrivateFocusOn"
        )
        var mac = Device("MAC-1", platform: .macOS, data: LabStoreData(settings: localOnlySettings))
        try mac.sync(folder, at: d(2026, 11, 10))

        // Raw JSON in shared folder must NOT contain device-local identifiers or desktop-only flags.
        let sharedFile = mac.engine.deviceFileURL(for: "MAC-1", in: folder)
        let rawText = String(decoding: try Data(contentsOf: sharedFile), as: UTF8.self)
        #expect(rawText.contains("黄泽"))
        #expect(!rawText.contains("MAC-PRIVATE-CAL-ID"))
        #expect(!rawText.contains("MAC-WRITE-CAL-ID"))
        #expect(!rawText.contains("com.tencent.xinWeChat"))
        #expect(!rawText.contains("MyPrivateFocusOn"))

        // Mac's own local settings remain completely intact.
        #expect(mac.data.settings == localOnlySettings)
    }

    @Test func pullAndMergeIsStrictlyReadOnlyAndPropagatesMissingFolderError() throws {
        let folder = tempFolder()
        let s = session(d(2026, 11, 12, 9), d(2026, 11, 12, 10))
        var mac = Device("MAC-1", platform: .macOS, data: LabStoreData(sessions: [s]))
        try mac.sync(folder, at: d(2026, 11, 12, 11))

        let phone = Device("IPHONE-1", platform: .iOS)
        let pulled = try phone.engine.pullAndMerge(folderURL: folder, device: phone.identity,
                                                   localData: phone.data, localState: phone.state,
                                                   now: d(2026, 11, 12, 12))
        #expect(pulled.didChangeLocalData)
        #expect(pulled.mergedData.sessions == [s])
        // Phase 1 must NOT touch local sync-state.json or write devices/IPHONE-1.json!
        #expect(!FileManager.default.fileExists(atPath: phone.engine.syncStateURL.path))
        #expect(!FileManager.default.fileExists(atPath: phone.engine.deviceFileURL(for: "IPHONE-1", in: folder).path))

        // Missing folder must throw rather than pretending 0 peers exist.
        let missing = folder.appendingPathComponent("does-not-exist", isDirectory: true)
        #expect(throws: LabStoreError.self) {
            _ = try phone.engine.pullAndMerge(folderURL: missing, device: phone.identity,
                                              localData: phone.data, localState: phone.state,
                                              now: d(2026, 11, 12, 12))
        }
    }

    // MARK: Filesystem

    @Test func filesystemRoundTripCorruptPeersAndNoOpIdempotency() throws {
        let folder = tempFolder()
        var mac = Device("MAC-1", platform: .macOS,
                         data: LabStoreData(sessions: [session(d(2026, 11, 1, 9), d(2026, 11, 1, 10))],
                                            settings: LabSettings(researcherName: "黄泽")))
        var phone = Device("IPHONE-1", platform: .iOS)
        let engine = mac.engine
        let devices = engine.devicesDirectoryURL(in: folder)

        try mac.sync(folder, at: d(2026, 11, 1, 12))
        let macFile = engine.deviceFileURL(for: "MAC-1", in: folder)
        #expect(FileManager.default.fileExists(atPath: macFile.path))
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("sync-manifest.json").path))
        #expect(FileManager.default.fileExists(atPath: mac.engine.syncStateURL.path))
        #expect(mac.engine.loadLocalSyncState() == mac.state)

        // Corrupt / future-format / evicted peer files are ignored without touching local data.
        try Data("{ not json".utf8).write(to: devices.appendingPathComponent("garbage.json"))
        var future = LabSyncEnvelope(device: SyncDeviceIdentity(deviceID: "FUTURE", deviceName: "F", platform: .other),
                                     exportedAt: d(2026, 11, 1), data: LabStoreData(), syncState: SyncState())
        future.envelopeVersion = 99
        try future.encodedJSON().write(to: devices.appendingPathComponent("FUTURE.json"))
        try Data().write(to: devices.appendingPathComponent(".EVICTED.json.icloud"))
        try Data("ignored".utf8).write(to: devices.appendingPathComponent("notes.txt"))

        let phoneOutcome = try phone.sync(folder, at: d(2026, 11, 1, 13))
        #expect(phoneOutcome.skippedCorruptFiles == 2)
        #expect(phoneOutcome.pendingDownloads == 1)
        #expect(phoneOutcome.peers.map(\.id) == ["MAC-1"])
        #expect(phone.data.sessions == mac.data.sessions)
        #expect(phone.data.settings.researcherName == "黄泽")

        // Mac sees the phone; then repeated no-op syncs never rewrite either device file.
        let macOutcome = try mac.sync(folder, at: d(2026, 11, 1, 14))
        #expect(macOutcome.peers.map(\.id) == ["IPHONE-1"])
        #expect(macOutcome.skippedCorruptFiles == 2)

        let phoneFile = engine.deviceFileURL(for: "IPHONE-1", in: folder)
        let macBytes = try Data(contentsOf: macFile), phoneBytes = try Data(contentsOf: phoneFile)
        let macMTime = try FileManager.default.attributesOfItem(atPath: macFile.path)[.modificationDate] as? Date
        let manifestURL = folder.appendingPathComponent("sync-manifest.json")
        let manifestBytes = try Data(contentsOf: manifestURL)
        let stateBytes = try Data(contentsOf: mac.engine.syncStateURL)

        for i in 0..<3 {
            let m = try mac.sync(folder, at: d(2026, 11, 1, 15, i))
            let p = try phone.sync(folder, at: d(2026, 11, 1, 16, i))
            #expect(!m.didWriteDeviceFile && !p.didWriteDeviceFile)
            #expect(!m.didChangeLocalData && !m.didChangeLocalState)
            #expect(!p.didChangeLocalData && !p.didChangeLocalState)
        }
        #expect(try Data(contentsOf: macFile) == macBytes)
        #expect(try Data(contentsOf: phoneFile) == phoneBytes)
        #expect(try FileManager.default.attributesOfItem(atPath: macFile.path)[.modificationDate] as? Date == macMTime)
        #expect(try Data(contentsOf: manifestURL) == manifestBytes)
        #expect(try Data(contentsOf: mac.engine.syncStateURL) == stateBytes)

        // A real edit rewrites only the editing device's file.
        mac.edit(at: d(2026, 11, 2)) { $0.dailyGoals["2026-11-02"] = "整理数据" }
        #expect(try mac.sync(folder, at: d(2026, 11, 2, 1)).didWriteDeviceFile)
        let p = try phone.sync(folder, at: d(2026, 11, 2, 2))
        #expect(p.didChangeLocalData)
        #expect(phone.data.dailyGoals["2026-11-02"] == "整理数据")
    }

    @Test func subMillisecondDatesDoNotCauseRewrites() throws {
        let folder = tempFolder()
        let start = Date(timeIntervalSince1970: 1_790_000_000.123456)
        var mac = Device("MAC-1", platform: .macOS,
                         data: LabStoreData(sessions: [LabSession(startTime: start, endTime: start.addingTimeInterval(3600.000789))]))
        mac.state.lastModifiedAt = start
        let now = Date(timeIntervalSince1970: 1_790_010_000.987654)
        #expect(try mac.sync(folder, at: now).didWriteDeviceFile)
        #expect(!(try mac.sync(folder, at: now.addingTimeInterval(60.000321)).didWriteDeviceFile))
    }

    @Test func missingOwnFileIsRewritten() throws {
        let folder = tempFolder()
        var mac = Device("MAC-1", platform: .macOS, data: LabStoreData(dailyGoals: ["2026-11-05": "x"]))
        try mac.sync(folder, at: d(2026, 11, 5))
        let file = mac.engine.deviceFileURL(for: "MAC-1", in: folder)
        try FileManager.default.removeItem(at: file)
        #expect(try mac.sync(folder, at: d(2026, 11, 5, 1)).didWriteDeviceFile)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test func loadLocalSyncStateFallsBackWhenMissingOrCorrupt() throws {
        let engine = SharedFolderSyncEngine(persistenceStore: LabPersistenceStore(fileURL: tempStoreURL()))
        #expect(engine.syncStateURL.lastPathComponent == "sync-state.json")
        #expect(engine.loadLocalSyncState() == SyncState())
        try FileManager.default.createDirectory(at: engine.syncStateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("garbage".utf8).write(to: engine.syncStateURL)
        #expect(engine.loadLocalSyncState() == SyncState())
        let state = SyncState(sharedSettingsUpdatedAt: d(2026, 1, 1))
        try engine.saveLocalSyncState(state)
        #expect(engine.loadLocalSyncState() == state)
    }
}

@Suite struct ISO8601StabilityTests {
    @Test func encodeDecodeEncodeIsStable() throws {
        let encoder = LabPersistenceStore.makeEncoder(), decoder = LabPersistenceStore.makeDecoder()
        for t in [1_790_003_600.124245, 1_790_010_000.987654, 0.0005, 1_767_196_800, 1_790_000_000.9996] {
            let first = try encoder.encode([Date(timeIntervalSince1970: t)])
            let second = try encoder.encode(try decoder.decode([Date].self, from: first))
            #expect(first == second)
        }
        #expect(LabPersistenceStore.iso8601String(Date(timeIntervalSince1970: 1_790_003_600.124245)) == "2026-09-21T15:13:20.124Z")
        #expect(LabPersistenceStore.iso8601String(Date(timeIntervalSince1970: 1_790_000_000.9996)) == "2026-09-21T14:13:21.000Z")
    }
}
