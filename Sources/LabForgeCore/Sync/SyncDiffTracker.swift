import Foundation

/// Records local edits into `SyncState` (tombstones and per-record edit timestamps).
///
/// Call `recordDiff` for every *user* edit (old data → new data). Never call it across a sync merge:
/// after `SharedFolderSyncEngine.synchronize`, adopt `SyncOutcome.mergedData` / `mergedState` as-is.
public enum SyncDiffTracker: Sendable {
    /// How long deletion markers are kept before pruning.
    public static let defaultTombstoneRetention: TimeInterval = 180 * 86_400

    public static func recordDiff(previous: LabStoreData, current: LabStoreData, into state: inout SyncState, at now: Date) {
        var changed = false

        // Sessions / tasks carry their own `updatedAt`; only deletions need a marker.
        changed = diffIdentified(previous.sessions, current.sessions, id: \.id, tombstones: &state.tombstones.sessions, at: now) || changed
        changed = diffIdentified(previous.tasks, current.tasks, id: \.id, tombstones: &state.tombstones.tasks, at: now) || changed

        // Spark notes: track edits / resolution in `sparkNoteUpdatedAt`.
        changed = diffTimestamped(previous.sparkNotes, current.sparkNotes, id: \.id,
                                  tombstones: &state.tombstones.sparkNotes,
                                  updatedAt: &state.sparkNoteUpdatedAt, at: now) || changed

        // Manual events only (system / ICS events are never persisted or synced).
        changed = diffTimestamped(previous.manualEvents.filter { $0.source == .manual },
                                  current.manualEvents.filter { $0.source == .manual }, id: \.id,
                                  tombstones: &state.tombstones.manualEvents,
                                  updatedAt: &state.manualEventUpdatedAt, at: now) || changed

        // Reflections keyed by date.
        for key in previous.dailyReflections.keys where current.dailyReflections[key] == nil {
            state.tombstones.dailyReflections[key] = now
            changed = true
        }
        for (key, r) in current.dailyReflections where previous.dailyReflections[key] != r {
            state.tombstones.dailyReflections[key] = nil
            changed = true
        }

        // Daily goals: blank and missing are the same "cleared" value; clearing is an edit too.
        for key in Set(previous.dailyGoals.keys).union(current.dailyGoals.keys) {
            if normalizedGoal(previous.dailyGoals[key]) != normalizedGoal(current.dailyGoals[key]) {
                state.dailyGoalUpdatedAt[key] = now
                changed = true
            }
        }

        // Non-subscription shared settings.
        let oldSnapshot = SyncedSettingsSnapshot(from: previous.settings)
        let newSnapshot = SyncedSettingsSnapshot(from: current.settings)
        if oldSnapshot.withoutSubscriptions != newSnapshot.withoutSubscriptions {
            state.sharedSettingsUpdatedAt = now
            changed = true
        }

        // ICS subscriptions are tracked per-item so a profile edit never resurrects a deleted feed.
        changed = diffTimestamped(oldSnapshot.icsSubscriptions, newSnapshot.icsSubscriptions, id: \.id,
                                  tombstones: &state.tombstones.icsSubscriptions,
                                  updatedAt: &state.icsSubscriptionUpdatedAt, at: now) || changed

        if changed { state.lastModifiedAt = now }
    }

    /// Prepares the state of a device that enables sync with existing records. Idempotent: it only
    /// fills timestamps that are missing, so it is safe to run before every sync.
    ///
    /// - Spark notes get `resolvedAt ?? createdAt`, manual events `min(startTime, now)` (a future start must not
    ///   outrank real edits), non-empty daily goals `now`.
    /// - `sharedSettingsUpdatedAt` is set to `now` only when it is `nil` *and* the shared settings differ
    ///   from a fresh install's defaults, so a brand-new iPhone adopts the Mac's profile on first sync.
    public static func bootstrapState(for data: LabStoreData, existing state: SyncState, at now: Date) -> SyncState {
        var out = state
        for note in data.sparkNotes where out.sparkNoteUpdatedAt[note.id] == nil {
            out.sparkNoteUpdatedAt[note.id] = max(note.createdAt, note.resolvedAt ?? note.createdAt)
        }
        for event in data.manualEvents where event.source == .manual && out.manualEventUpdatedAt[event.id] == nil {
            out.manualEventUpdatedAt[event.id] = min(event.startTime, now)
        }
        for (key, goal) in data.dailyGoals where normalizedGoal(goal) != nil && out.dailyGoalUpdatedAt[key] == nil {
            out.dailyGoalUpdatedAt[key] = now
        }
        for sub in data.settings.icsSubscriptions where out.icsSubscriptionUpdatedAt[sub.id] == nil {
            out.icsSubscriptionUpdatedAt[sub.id] = now
        }
        if out.sharedSettingsUpdatedAt == nil,
           SyncedSettingsSnapshot(from: data.settings).withoutSubscriptions != SyncedSettingsSnapshot.defaults.withoutSubscriptions {
            out.sharedSettingsUpdatedAt = now
        }
        return out
    }

    /// Drops tombstones deleted before `cutoff`.
    public static func pruneTombstones(in state: inout SyncState, olderThan cutoff: Date) {
        func prune<K: Hashable>(_ map: inout [K: Date]) { map = map.filter { $0.value >= cutoff } }
        prune(&state.tombstones.sessions)
        prune(&state.tombstones.tasks)
        prune(&state.tombstones.sparkNotes)
        prune(&state.tombstones.dailyReflections)
        prune(&state.tombstones.manualEvents)
        prune(&state.tombstones.icsSubscriptions)
    }

    /// Trimmed goal, or `nil` when missing / blank.
    static func normalizedGoal(_ goal: String?) -> String? {
        guard let trimmed = goal?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    // MARK: Helpers

    /// Tombstones removed IDs; clears the tombstone of IDs that are present again. Returns whether anything changed.
    private static func diffIdentified<T: Equatable, ID: Hashable>(
        _ previous: [T], _ current: [T], id: KeyPath<T, ID>, tombstones: inout [ID: Date], at now: Date
    ) -> Bool {
        let old = Dictionary(previous.map { ($0[keyPath: id], $0) }, uniquingKeysWith: { _, last in last })
        let new = Dictionary(current.map { ($0[keyPath: id], $0) }, uniquingKeysWith: { _, last in last })
        var changed = false
        for key in old.keys where new[key] == nil {
            tombstones[key] = now
            changed = true
        }
        for (key, item) in new where old[key] != item {
            tombstones[key] = nil
            changed = true
        }
        return changed
    }

    /// Like `diffIdentified`, additionally stamping added / edited items in `updatedAt`.
    private static func diffTimestamped<T: Equatable, ID: Hashable>(
        _ previous: [T], _ current: [T], id: KeyPath<T, ID>,
        tombstones: inout [ID: Date], updatedAt: inout [ID: Date], at now: Date
    ) -> Bool {
        let old = Dictionary(previous.map { ($0[keyPath: id], $0) }, uniquingKeysWith: { _, last in last })
        let new = Dictionary(current.map { ($0[keyPath: id], $0) }, uniquingKeysWith: { _, last in last })
        var changed = false
        for key in old.keys where new[key] == nil {
            tombstones[key] = now
            updatedAt[key] = nil
            changed = true
        }
        for (key, item) in new where old[key] != item {
            tombstones[key] = nil
            updatedAt[key] = now
            changed = true
        }
        return changed
    }
}
