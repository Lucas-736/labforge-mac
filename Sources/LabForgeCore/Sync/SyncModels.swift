import Foundation

// MARK: - Device identity

/// Platform of a syncing device. Unknown raw values decode as `.other`.
public enum SyncPlatform: String, Codable, Sendable, Hashable, CaseIterable {
    case macOS
    case iOS
    case other

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? ""
        self = SyncPlatform(rawValue: raw) ?? .other
    }

    /// The platform this binary was compiled for.
    public static var current: SyncPlatform {
        #if os(macOS)
        return .macOS
        #elseif os(iOS)
        return .iOS
        #else
        return .other
        #endif
    }
}

/// A device taking part in shared-folder sync. `deviceID` is stable per install.
public struct SyncDeviceIdentity: Codable, Sendable, Equatable, Hashable {
    public var deviceID: String
    public var deviceName: String
    public var platform: SyncPlatform

    public init(deviceID: String, deviceName: String, platform: SyncPlatform = .current) {
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.platform = platform
    }
}

// MARK: - Shared settings

/// The cross-device subset of `LabSettings` (profile, targets, focus & shutdown habits, ICS feeds).
///
/// Device-local settings (appearance, launch at login, Dock icon, menu bar style, sounds, shortcuts,
/// focus guard, sleep prompt, system calendars, macOS Focus shortcuts, reminders) are never part of it.
public struct SyncedSettingsSnapshot: Codable, Sendable, Equatable, Hashable {
    public var researcherName: String
    public var labName: String
    public var researchFocus: String
    public var dailyTargetHours: Double
    public var weeklyTargetHours: Double
    public var weeklyFocusDaysTarget: Int
    public var defaultFocusMinutes: Int
    public var gentleWakePromptEnabled: Bool
    public var gapMicroActions: [String]
    public var autoStopUnattendedEnabled: Bool
    public var maxSessionHours: Int
    public var singleTaskWallModeEnabled: Bool
    public var shutdownEnabled: Bool
    public var shutdownHour: Int
    public var shutdownMinute: Int
    public var icsSubscriptions: [CalendarSubscription]

    public init(from settings: LabSettings) {
        // Trimmed like `LabSettings.encode`, so an in-memory value equals its persisted round trip.
        researcherName = settings.researcherName.trimmingCharacters(in: .whitespacesAndNewlines)
        labName = settings.trimmedLabName
        researchFocus = settings.trimmedResearchFocus
        dailyTargetHours = settings.dailyTargetHours
        weeklyTargetHours = settings.weeklyTargetHours
        weeklyFocusDaysTarget = settings.weeklyFocusDaysTarget
        defaultFocusMinutes = settings.defaultFocusMinutes
        gentleWakePromptEnabled = settings.gentleWakePromptEnabled
        gapMicroActions = settings.gapMicroActions
        autoStopUnattendedEnabled = settings.autoStopUnattendedEnabled
        maxSessionHours = settings.maxSessionHours
        singleTaskWallModeEnabled = settings.singleTaskWallModeEnabled
        shutdownEnabled = settings.shutdownEnabled
        shutdownHour = settings.shutdownHour
        shutdownMinute = settings.shutdownMinute
        icsSubscriptions = settings.icsSubscriptions
    }

    /// `settings` with only the shared fields overwritten; every device-local field is preserved.
    /// Values pass through `LabSettings`' clamping / cleaning observers.
    public func applying(to settings: LabSettings) -> LabSettings {
        var out = settings
        out.researcherName = researcherName
        out.labName = labName
        out.researchFocus = researchFocus
        out.dailyTargetHours = dailyTargetHours
        out.weeklyTargetHours = weeklyTargetHours
        out.weeklyFocusDaysTarget = weeklyFocusDaysTarget
        out.defaultFocusMinutes = defaultFocusMinutes
        out.gentleWakePromptEnabled = gentleWakePromptEnabled
        out.gapMicroActions = gapMicroActions
        out.autoStopUnattendedEnabled = autoStopUnattendedEnabled
        out.maxSessionHours = maxSessionHours
        out.singleTaskWallModeEnabled = singleTaskWallModeEnabled
        out.shutdownEnabled = shutdownEnabled
        out.shutdownHour = shutdownHour
        out.shutdownMinute = shutdownMinute
        out.icsSubscriptions = icsSubscriptions
        return out
    }

    /// Snapshot of a brand-new install's defaults.
    public static var defaults: SyncedSettingsSnapshot { SyncedSettingsSnapshot(from: LabSettings()) }

    /// Copy with `icsSubscriptions` cleared, so profile / target edits can be compared independently of
    /// per-subscription ICS additions, edits, and deletions.
    public var withoutSubscriptions: SyncedSettingsSnapshot {
        var copy = self
        copy.icsSubscriptions = []
        return copy
    }

    /// Applies only non-subscription shared settings, preserving `settings.icsSubscriptions` and all
    /// device-local fields.
    public func applyingNonSubscriptionFields(to settings: LabSettings) -> LabSettings {
        var out = applying(to: settings)
        out.icsSubscriptions = settings.icsSubscriptions
        return out
    }
}

// MARK: - Tombstones

/// Deletion markers (`id → deletedAt`). A record whose last update is not newer than its tombstone is dropped.
///
/// UUID-keyed maps are encoded as JSON objects keyed by `uuidString`; invalid keys are skipped when decoding.
public struct SyncTombstones: Codable, Sendable, Equatable, Hashable {
    public var sessions: [UUID: Date]
    public var tasks: [UUID: Date]
    public var sparkNotes: [UUID: Date]
    /// Keyed by `yyyy-MM-dd`.
    public var dailyReflections: [String: Date]
    /// Keyed by `HardEvent.id`.
    public var manualEvents: [String: Date]
    public var icsSubscriptions: [UUID: Date]

    public init(
        sessions: [UUID: Date] = [:],
        tasks: [UUID: Date] = [:],
        sparkNotes: [UUID: Date] = [:],
        dailyReflections: [String: Date] = [:],
        manualEvents: [String: Date] = [:],
        icsSubscriptions: [UUID: Date] = [:]
    ) {
        self.sessions = sessions
        self.tasks = tasks
        self.sparkNotes = sparkNotes
        self.dailyReflections = dailyReflections
        self.manualEvents = manualEvents
        self.icsSubscriptions = icsSubscriptions
    }

    public var isEmpty: Bool {
        sessions.isEmpty && tasks.isEmpty && sparkNotes.isEmpty && dailyReflections.isEmpty
            && manualEvents.isEmpty && icsSubscriptions.isEmpty
    }

    /// Union keeping the newest deletion timestamp per key.
    public func merging(_ other: SyncTombstones) -> SyncTombstones {
        func newest<K: Hashable>(_ a: [K: Date], _ b: [K: Date]) -> [K: Date] { a.merging(b) { max($0, $1) } }
        return SyncTombstones(
            sessions: newest(sessions, other.sessions),
            tasks: newest(tasks, other.tasks),
            sparkNotes: newest(sparkNotes, other.sparkNotes),
            dailyReflections: newest(dailyReflections, other.dailyReflections),
            manualEvents: newest(manualEvents, other.manualEvents),
            icsSubscriptions: newest(icsSubscriptions, other.icsSubscriptions)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case sessions, tasks, sparkNotes, dailyReflections, manualEvents, icsSubscriptions
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            sessions: SyncCoding.decodeUUIDMap(c, .sessions),
            tasks: SyncCoding.decodeUUIDMap(c, .tasks),
            sparkNotes: SyncCoding.decodeUUIDMap(c, .sparkNotes),
            dailyReflections: SyncCoding.decodeStringMap(c, .dailyReflections),
            manualEvents: SyncCoding.decodeStringMap(c, .manualEvents),
            icsSubscriptions: SyncCoding.decodeUUIDMap(c, .icsSubscriptions)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(SyncCoding.stringKeyed(sessions), forKey: .sessions)
        try c.encode(SyncCoding.stringKeyed(tasks), forKey: .tasks)
        try c.encode(SyncCoding.stringKeyed(sparkNotes), forKey: .sparkNotes)
        try c.encode(dailyReflections, forKey: .dailyReflections)
        try c.encode(manualEvents, forKey: .manualEvents)
        try c.encode(SyncCoding.stringKeyed(icsSubscriptions), forKey: .icsSubscriptions)
    }
}

// MARK: - Sync state

/// Per-device sync metadata, stored beside `records.json` as `sync-state.json` and embedded in each
/// shared-folder snapshot. Kept outside `LabStoreData` so the records schema stays unchanged.
///
/// Decoding is resilient: missing or malformed keys fall back to empty defaults.
public struct SyncState: Codable, Sendable, Equatable, Hashable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var tombstones: SyncTombstones
    /// Last edit (including clearing) of `dailyGoals[dateKey]`.
    public var dailyGoalUpdatedAt: [String: Date]
    /// Last edit of a manual `HardEvent` by `id` (events have no `updatedAt` of their own).
    public var manualEventUpdatedAt: [String: Date]
    /// Last edit / resolution of a `SparkNote` by `id`.
    public var sparkNoteUpdatedAt: [UUID: Date]
    /// Last edit of each `CalendarSubscription` by `id` (merged independently of other shared settings).
    public var icsSubscriptionUpdatedAt: [UUID: Date]
    /// Last edit of the non-subscription `SyncedSettingsSnapshot`. `nil` on a fresh, unedited device, so
    /// another device's existing profile and targets win on first sync.
    public var sharedSettingsUpdatedAt: Date?
    /// Last time a local change was recorded by `SyncDiffTracker`.
    public var lastModifiedAt: Date?

    public init(
        schemaVersion: Int = SyncState.currentSchemaVersion,
        tombstones: SyncTombstones = SyncTombstones(),
        dailyGoalUpdatedAt: [String: Date] = [:],
        manualEventUpdatedAt: [String: Date] = [:],
        sparkNoteUpdatedAt: [UUID: Date] = [:],
        icsSubscriptionUpdatedAt: [UUID: Date] = [:],
        sharedSettingsUpdatedAt: Date? = nil,
        lastModifiedAt: Date? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.tombstones = tombstones
        self.dailyGoalUpdatedAt = dailyGoalUpdatedAt
        self.manualEventUpdatedAt = manualEventUpdatedAt
        self.sparkNoteUpdatedAt = sparkNoteUpdatedAt
        self.icsSubscriptionUpdatedAt = icsSubscriptionUpdatedAt
        self.sharedSettingsUpdatedAt = sharedSettingsUpdatedAt
        self.lastModifiedAt = lastModifiedAt
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, tombstones, dailyGoalUpdatedAt, manualEventUpdatedAt, sparkNoteUpdatedAt
        case icsSubscriptionUpdatedAt, sharedSettingsUpdatedAt, lastModifiedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            schemaVersion: ((try? c.decodeIfPresent(Int.self, forKey: .schemaVersion)) ?? nil) ?? SyncState.currentSchemaVersion,
            tombstones: ((try? c.decodeIfPresent(SyncTombstones.self, forKey: .tombstones)) ?? nil) ?? SyncTombstones(),
            dailyGoalUpdatedAt: SyncCoding.decodeStringMap(c, .dailyGoalUpdatedAt),
            manualEventUpdatedAt: SyncCoding.decodeStringMap(c, .manualEventUpdatedAt),
            sparkNoteUpdatedAt: SyncCoding.decodeUUIDMap(c, .sparkNoteUpdatedAt),
            icsSubscriptionUpdatedAt: SyncCoding.decodeUUIDMap(c, .icsSubscriptionUpdatedAt),
            sharedSettingsUpdatedAt: (try? c.decodeIfPresent(Date.self, forKey: .sharedSettingsUpdatedAt)) ?? nil,
            lastModifiedAt: (try? c.decodeIfPresent(Date.self, forKey: .lastModifiedAt)) ?? nil
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schemaVersion, forKey: .schemaVersion)
        try c.encode(tombstones, forKey: .tombstones)
        try c.encode(dailyGoalUpdatedAt, forKey: .dailyGoalUpdatedAt)
        try c.encode(manualEventUpdatedAt, forKey: .manualEventUpdatedAt)
        try c.encode(SyncCoding.stringKeyed(sparkNoteUpdatedAt), forKey: .sparkNoteUpdatedAt)
        try c.encode(SyncCoding.stringKeyed(icsSubscriptionUpdatedAt), forKey: .icsSubscriptionUpdatedAt)
        try c.encodeIfPresent(sharedSettingsUpdatedAt, forKey: .sharedSettingsUpdatedAt)
        try c.encodeIfPresent(lastModifiedAt, forKey: .lastModifiedAt)
    }
}

// MARK: - Envelope

/// One device's snapshot in the shared folder (`devices/<deviceID>.json`).
///
/// Always encode / decode with `encodedJSON()` / `decode(from:)`, which use `LabPersistenceStore`'s
/// ISO 8601 (millisecond) date strategy so `data` stays readable exactly like `records.json`.
public struct LabSyncEnvelope: Codable, Sendable, Equatable {
    public static let currentEnvelopeVersion = 1

    public var envelopeVersion: Int
    public var device: SyncDeviceIdentity
    public var exportedAt: Date
    public var data: LabStoreData
    public var syncState: SyncState

    public init(
        envelopeVersion: Int = LabSyncEnvelope.currentEnvelopeVersion,
        device: SyncDeviceIdentity,
        exportedAt: Date,
        data: LabStoreData,
        syncState: SyncState
    ) {
        self.envelopeVersion = envelopeVersion
        self.device = device
        self.exportedAt = exportedAt
        self.data = data
        self.syncState = syncState
    }

    public func encodedJSON() throws -> Data {
        try LabPersistenceStore.makeEncoder().encode(self)
    }

    public static func decode(from raw: Data) throws -> LabSyncEnvelope {
        try LabPersistenceStore.makeDecoder().decode(LabSyncEnvelope.self, from: raw)
    }

    /// Strips device-local settings (system calendar IDs, distraction bundle IDs, Focus shortcuts, Dock/menu bar
    /// preferences, etc.) while keeping the shared `LabStoreData` wire format unchanged.
    public static func redactedForSharing(_ data: LabStoreData) -> LabStoreData {
        var copy = data
        copy.settings = SyncedSettingsSnapshot(from: data.settings).applying(to: LabSettings())
        return copy
    }

    /// JSON of everything except `exportedAt`, used to skip rewriting an unchanged snapshot.
    func contentFingerprint() throws -> Data {
        try LabPersistenceStore.makeEncoder().encode(
            Fingerprint(envelopeVersion: envelopeVersion, device: device, data: data, syncState: syncState))
    }

    private struct Fingerprint: Encodable {
        var envelopeVersion: Int
        var device: SyncDeviceIdentity
        var data: LabStoreData
        var syncState: SyncState
    }
}

// MARK: - Results

/// A peer device seen in the shared folder.
public struct SyncPeerInfo: Sendable, Equatable, Hashable, Identifiable {
    public var id: String { device.deviceID }
    public var device: SyncDeviceIdentity
    public var lastExportedAt: Date

    public init(device: SyncDeviceIdentity, lastExportedAt: Date) {
        self.device = device
        self.lastExportedAt = lastExportedAt
    }
}

/// Result of the read-only pull & merge phase (`SharedFolderSyncEngine.pullAndMerge`).
///
/// The engine touches neither local `sync-state.json` nor the device snapshot in this phase, so a
/// `@MainActor` caller can verify edit / configuration generations before committing to disk and
/// then calling `publishSnapshot`.
public struct SyncPullResult: Sendable, Equatable {
    public var mergedData: LabStoreData
    public var mergedState: SyncState
    public var didChangeLocalData: Bool
    public var didChangeLocalState: Bool
    public var peers: [SyncPeerInfo]
    public var syncedAt: Date
    public var skippedCorruptFiles: Int
    public var pendingDownloads: Int

    public init(
        mergedData: LabStoreData,
        mergedState: SyncState,
        didChangeLocalData: Bool,
        didChangeLocalState: Bool,
        peers: [SyncPeerInfo],
        syncedAt: Date,
        skippedCorruptFiles: Int,
        pendingDownloads: Int = 0
    ) {
        self.mergedData = mergedData
        self.mergedState = mergedState
        self.didChangeLocalData = didChangeLocalData
        self.didChangeLocalState = didChangeLocalState
        self.peers = peers
        self.syncedAt = syncedAt
        self.skippedCorruptFiles = skippedCorruptFiles
        self.pendingDownloads = pendingDownloads
    }
}

/// Result of `SharedFolderSyncEngine.synchronize`. The caller persists `mergedData` when
/// `didChangeLocalData` is `true` (the engine itself already saved `mergedState`).
public struct SyncOutcome: Sendable, Equatable {
    public var mergedData: LabStoreData
    public var mergedState: SyncState
    public var didChangeLocalData: Bool
    public var didChangeLocalState: Bool
    public var peers: [SyncPeerInfo]
    public var syncedAt: Date
    /// Peer snapshots that could not be read or decoded (ignored this round).
    public var skippedCorruptFiles: Int
    /// Peer snapshots still evicted in iCloud; a download was requested and they will be read next time.
    public var pendingDownloads: Int
    /// `true` when this device's snapshot was (re)written to the shared folder.
    public var didWriteDeviceFile: Bool

    public init(
        mergedData: LabStoreData,
        mergedState: SyncState,
        didChangeLocalData: Bool,
        didChangeLocalState: Bool,
        peers: [SyncPeerInfo],
        syncedAt: Date,
        skippedCorruptFiles: Int,
        pendingDownloads: Int = 0,
        didWriteDeviceFile: Bool = false
    ) {
        self.mergedData = mergedData
        self.mergedState = mergedState
        self.didChangeLocalData = didChangeLocalData
        self.didChangeLocalState = didChangeLocalState
        self.peers = peers
        self.syncedAt = syncedAt
        self.skippedCorruptFiles = skippedCorruptFiles
        self.pendingDownloads = pendingDownloads
        self.didWriteDeviceFile = didWriteDeviceFile
    }
}

// MARK: - Coding helpers

enum SyncCoding {
    static func stringKeyed(_ map: [UUID: Date]) -> [String: Date] {
        var out: [String: Date] = [:]
        for (k, v) in map { out[k.uuidString] = v }
        return out
    }

    static func decodeUUIDMap<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> [UUID: Date] {
        var out: [UUID: Date] = [:]
        for (k, v) in decodeStringMap(c, key) {
            if let id = UUID(uuidString: k) { out[id] = v }
        }
        return out
    }

    /// Element-wise lossy: one malformed date never drops the others.
    static func decodeStringMap<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> [String: Date] {
        let raw = ((try? c.decodeIfPresent([String: LossyDate].self, forKey: key)) ?? nil) ?? [:]
        var out: [String: Date] = [:]
        for (k, v) in raw {
            if let date = v.value { out[k] = date }
        }
        return out
    }
}

/// Decodes through `singleValueContainer().decode(Date.self)` so the decoder's date strategy applies
/// (`Date(from:)` alone would bypass it); yields `nil` instead of failing the enclosing map.
private struct LossyDate: Decodable, Sendable {
    let value: Date?

    init(from decoder: Decoder) throws {
        value = try? decoder.singleValueContainer().decode(Date.self)
    }
}
