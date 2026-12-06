import Foundation

/// Deterministic, order-independent last-writer-wins merge of the local store with peer snapshots.
///
/// Convergence guarantees:
/// - Timestamps are compared at ISO-8601 millisecond precision (matching `LabPersistenceStore.iso8601String`),
///   so sub-millisecond in-memory noise cannot cause divergence after a JSON round trip.
/// - Equal-timestamp conflicts break symmetrically across every device by semantic precedence (e.g.
///   resolved spark notes beat unresolved) and then lexicographical comparison of canonical sorted-key
///   JSON bytes — never "local wins" — so two devices with the same timestamp always converge to the
///   exact same record.
/// - ICS subscriptions merge per-item (`icsSubscriptionUpdatedAt[id]` vs `tombstones.icsSubscriptions[id]`),
///   independent of profile/target `sharedSettingsUpdatedAt`.
/// - Tombstones and cleared daily-goal timestamps are NOT auto-pruned during merge, so an offline device
///   reconnecting after 180+ days cannot resurrect deleted records. Call `SyncDiffTracker.pruneTombstones`
///   explicitly only when retiring old peer snapshots.
public enum SyncMergeEngine: Sendable {
    public static func merge(
        localData: LabStoreData,
        localState: SyncState,
        remotes: [LabSyncEnvelope],
        now: Date
    ) -> (data: LabStoreData, state: SyncState, didChangeData: Bool, didChangeState: Bool) {
        let sides = [Side(data: localData, state: localState)]
            + remotes.sorted { $0.device.deviceID < $1.device.deviceID }.map { Side(data: $0.data, state: $0.syncState) }

        var tombstones = sides.dropFirst().reduce(localState.tombstones) { $0.merging($1.state.tombstones) }

        // Sessions
        let sessions = pickNewest(sides, items: { $0.data.sessions }, key: \.id, stamp: { s, _ in s.updatedAt })
            .filter { pick in tombstones.sessions[pick.key].map { serializedMillis($0) < serializedMillis(pick.value.stamp) } ?? true }

        // Tasks
        let tasks = pickNewest(sides, items: { $0.data.tasks }, key: \.id, stamp: { t, _ in t.updatedAt })
            .filter { pick in tombstones.tasks[pick.key].map { serializedMillis($0) < serializedMillis(pick.value.stamp) } ?? true }

        // Reflections
        let reflections = pickNewest(
            sides,
            items: { side in side.data.dailyReflections.map { key, r in var c = r; c.dateKey = key; return c } },
            key: \.dateKey, stamp: { r, _ in r.updatedAt }
        ).filter { pick in tombstones.dailyReflections[pick.key].map { serializedMillis($0) < serializedMillis(pick.value.stamp) } ?? true }

        // Spark notes
        let notes = pickNewest(
            sides, items: { $0.data.sparkNotes }, key: \.id,
            stamp: { n, side in max(n.createdAt, side.state.sparkNoteUpdatedAt[n.id] ?? .distantPast) },
            semanticTieOrder: { a, b in
                if a.isResolved != b.isResolved { return a.isResolved ? .orderedDescending : .orderedAscending }
                return .orderedSame
            }
        ).filter { pick in tombstones.sparkNotes[pick.key].map { serializedMillis($0) < serializedMillis(pick.value.stamp) } ?? true }

        // Manual events
        let events = pickNewest(
            sides, items: { $0.data.manualEvents.filter { $0.source == .manual } }, key: \.id,
            stamp: { e, side in side.state.manualEventUpdatedAt[e.id] ?? e.startTime }
        ).filter { pick in tombstones.manualEvents[pick.key].map { serializedMillis($0) < serializedMillis(pick.value.stamp) } ?? true }

        // Daily goals (symmetric tie-breaking on equal millisecond timestamps)
        var goals: [String: String] = [:]
        var goalStamps: [String: Date] = [:]
        var goalKeys = Set<String>()
        for side in sides {
            goalKeys.formUnion(side.data.dailyGoals.keys)
            goalKeys.formUnion(side.state.dailyGoalUpdatedAt.keys)
        }
        for key in goalKeys {
            var best: (value: String?, stamp: Date?)?
            for side in sides {
                let raw = side.data.dailyGoals[key]
                let value = SyncDiffTracker.normalizedGoal(raw) == nil ? nil : raw
                let stamp = side.state.dailyGoalUpdatedAt[key]
                guard let current = best else { best = (value, stamp); continue }
                if goalCandidate(value, stamp: stamp, beats: current.value, stamp: current.stamp) {
                    best = (value, stamp)
                }
            }
            if let value = best?.value { goals[key] = value }
            if let stamp = best?.stamp { goalStamps[key] = stamp }
        }

        // Non-subscription shared settings (symmetric tie-breaking on equal millisecond timestamps)
        var settingsWinner: (snapshot: SyncedSettingsSnapshot, stamp: Date?)?
        for side in sides {
            let candidateSnapshot = SyncedSettingsSnapshot(from: side.data.settings).withoutSubscriptions
            let candidateStamp = side.state.sharedSettingsUpdatedAt
            guard let current = settingsWinner else {
                settingsWinner = (candidateSnapshot, candidateStamp)
                continue
            }
            if settingsCandidate(candidateSnapshot, stamp: candidateStamp, beats: current.snapshot, stamp: current.stamp) {
                settingsWinner = (candidateSnapshot, candidateStamp)
            }
        }
        let chosenSettingsSnapshot = settingsWinner?.snapshot ?? SyncedSettingsSnapshot(from: localData.settings).withoutSubscriptions
        let chosenSettingsStamp = settingsWinner?.stamp

        // ICS subscriptions: merged per-item independently of other shared settings
        let subscriptions = pickNewest(
            sides,
            items: { $0.data.settings.icsSubscriptions },
            key: \.id,
            stamp: { sub, side in
                side.state.icsSubscriptionUpdatedAt[sub.id]
                    ?? side.state.sharedSettingsUpdatedAt
                    ?? .distantPast
            }
        ).filter { pick in
            tombstones.icsSubscriptions[pick.key].map { serializedMillis($0) < serializedMillis(pick.value.stamp) } ?? true
        }
        let sortedSubscriptions = subscriptions.values
            .map(\.item)
            .sorted { $0.id.uuidString < $1.id.uuidString }

        // Assemble
        var data = localData
        data.schemaVersion = LabStoreData.currentSchemaVersion
        data.sessions = sessions.values.map(\.item)
            .sorted { ($0.startTime, $0.id.uuidString) < ($1.startTime, $1.id.uuidString) }
        data.tasks = LabPersistenceStore.sortedTasks(tasks.values.map(\.item))
        data.dailyReflections = reflections.mapValues(\.item)
        data.sparkNotes = LabPersistenceStore.sortedNotes(notes.values.map(\.item))
        data.manualEvents = LabPersistenceStore.mergedManualEvents(events.values.map(\.item), [])
        data.dailyGoals = goals
        var mergedSettings = chosenSettingsSnapshot.applyingNonSubscriptionFields(to: localData.settings)
        mergedSettings.icsSubscriptions = sortedSubscriptions
        data.settings = mergedSettings
        data = LabPersistenceStore.enforceDailyFocusCap(LabPersistenceStore.normalizeActiveSessions(data))

        // Tombstones of surviving records are superseded; remaining tombstones & cleared goal timestamps
        // stay intact so old offline snapshots cannot resurrect deleted records.
        for id in sessions.keys { tombstones.sessions[id] = nil }
        for id in tasks.keys { tombstones.tasks[id] = nil }
        for key in reflections.keys { tombstones.dailyReflections[key] = nil }
        for id in notes.keys { tombstones.sparkNotes[id] = nil }
        for id in events.keys { tombstones.manualEvents[id] = nil }
        for sub in data.settings.icsSubscriptions { tombstones.icsSubscriptions[sub.id] = nil }

        let survivingSubIDs = Set(data.settings.icsSubscriptions.map(\.id))
        var state = localState
        state.schemaVersion = SyncState.currentSchemaVersion
        state.tombstones = tombstones
        state.sparkNoteUpdatedAt = notes.compactMapValues { $0.side.state.sparkNoteUpdatedAt[$0.item.id] }
        state.manualEventUpdatedAt = events.compactMapValues { $0.side.state.manualEventUpdatedAt[$0.item.id] }
        state.icsSubscriptionUpdatedAt = subscriptions.reduce(into: [:]) { acc, pair in
            guard survivingSubIDs.contains(pair.key) else { return }
            if let stamp = pair.value.side.state.icsSubscriptionUpdatedAt[pair.key]
                ?? pair.value.side.state.sharedSettingsUpdatedAt {
                acc[pair.key] = stamp
            }
        }
        state.sharedSettingsUpdatedAt = chosenSettingsStamp
        state.dailyGoalUpdatedAt = goalStamps

        return (data, state, data != localData, state != localState)
    }

    // MARK: Helpers

    private struct Side {
        var data: LabStoreData
        var state: SyncState
    }

    private struct Pick<T> {
        var item: T
        var stamp: Date
        var side: Side
    }

    /// Rounded millisecond epoch matching `LabPersistenceStore.iso8601String`.
    static func serializedMillis(_ date: Date) -> Double {
        (date.timeIntervalSince1970 * 1000).rounded()
    }

    private static func canonicalBytes<T: Encodable>(_ value: T) -> Data {
        (try? LabPersistenceStore.makeEncoder().encode(value)) ?? Data()
    }

    private static func compareBytes(_ lhs: Data, _ rhs: Data) -> ComparisonResult {
        let count = min(lhs.count, rhs.count)
        for i in 0..<count {
            if lhs[i] != rhs[i] { return lhs[i] < rhs[i] ? .orderedAscending : .orderedDescending }
        }
        if lhs.count != rhs.count { return lhs.count < rhs.count ? .orderedAscending : .orderedDescending }
        return .orderedSame
    }

    private static func goalCandidate(_ aVal: String?, stamp aStamp: Date?, beats bVal: String?, stamp bStamp: Date?) -> Bool {
        switch (aStamp, bStamp) {
        case (nil, nil):
            let lhs = aVal ?? "", rhs = bVal ?? ""
            return lhs > rhs
        case (.some, nil):
            return true
        case (nil, .some):
            return false
        case let (.some(ta), .some(tb)):
            let ma = serializedMillis(ta), mb = serializedMillis(tb)
            if ma != mb { return ma > mb }
            // Exact millisecond tie: deterministic symmetric ordering (non-empty > cleared, then UTF-8 order).
            let lhs = aVal ?? "", rhs = bVal ?? ""
            return lhs > rhs
        }
    }

    private static func settingsCandidate(
        _ a: SyncedSettingsSnapshot,
        stamp aStamp: Date?,
        beats b: SyncedSettingsSnapshot,
        stamp bStamp: Date?
    ) -> Bool {
        switch (aStamp, bStamp) {
        case (nil, nil):
            return false
        case (.some, nil):
            return true
        case (nil, .some):
            return false
        case let (.some(ta), .some(tb)):
            let ma = serializedMillis(ta), mb = serializedMillis(tb)
            if ma != mb { return ma > mb }
            guard a != b else { return false }
            return compareBytes(canonicalBytes(a), canonicalBytes(b)) == .orderedDescending
        }
    }

    /// Picks the winning item per key across `sides` using millisecond timestamps and a globally
    /// symmetric tie-breaker (semantic order first, then canonical JSON byte order).
    private static func pickNewest<T: Equatable & Encodable, K: Hashable>(
        _ sides: [Side],
        items: (Side) -> [T],
        key: KeyPath<T, K>,
        stamp: (T, Side) -> Date,
        semanticTieOrder: (T, T) -> ComparisonResult = { _, _ in .orderedSame }
    ) -> [K: Pick<T>] {
        var out: [K: Pick<T>] = [:]
        for side in sides {
            for item in items(side) {
                let k = item[keyPath: key]
                let s = stamp(item, side)
                if let current = out[k] {
                    let msNew = serializedMillis(s)
                    let msCur = serializedMillis(current.stamp)
                    if msNew < msCur { continue }
                    if msNew == msCur {
                        let semantic = semanticTieOrder(item, current.item)
                        if semantic == .orderedAscending { continue }
                        if semantic == .orderedSame {
                            guard item != current.item,
                                  compareBytes(canonicalBytes(item), canonicalBytes(current.item)) == .orderedDescending else {
                                continue
                            }
                        }
                    }
                }
                out[k] = Pick(item: item, stamp: s, side: side)
            }
        }
        return out
    }
}
