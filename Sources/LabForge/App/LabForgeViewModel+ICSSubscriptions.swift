import Foundation
import LabForgeCore

/// v1.4: read-only ICS / webcal course-timetable subscriptions (independent of Apple Calendar).
///
/// Feeds are fetched and parsed off the main actor by `ICSSubscriptionService`, cached in
/// `ics-cache.json` + `ics-feeds/<uuid>.ics` for offline use and timezone/window re-expansion,
/// and merged into the hard schedule as `.icsSubscription` events.
extension LabForgeViewModel {

    enum ICSSyncState: Equatable, Sendable {
        case idle
        case syncing
        /// Last successful sync time, event count, and whether the offline disk cache persisted cleanly.
        case synced(Date, Int, cached: Bool = true)
        case failed(String)
    }

    /// Days shown in 「近期安排」 (today excluded).
    static let upcomingDayCount = 7
    /// Background syncs skip feeds refreshed within this window.
    static let icsStaleInterval: TimeInterval = 60 * 60
    /// Periodic check interval while the app stays running with enabled subscriptions.
    static let icsPeriodicCheckIntervalSeconds: Int = 15 * 60

    // MARK: Derived

    var icsSubscriptions: [CalendarSubscription] { data.settings.icsSubscriptions }

    var enabledICSSubscriptions: [CalendarSubscription] { icsSubscriptions.filter(\.isEnabled) }

    var isAnyICSSubscriptionSyncing: Bool {
        enabledICSSubscriptions.contains { icsSyncStates[$0.id] == .syncing }
    }

    func icsSyncState(for id: UUID) -> ICSSyncState { icsSyncStates[id] ?? .idle }

    /// Display title for a subscription: custom user name → parsed `X-WR-CALNAME` → host.
    func icsDisplayName(for subscription: CalendarSubscription) -> String {
        if !subscription.name.isEmpty { return subscription.name }
        if let feed = validICSFeed(for: subscription), let name = feed.calendarName?
            .trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { return name }
        return subscription.effectiveName
    }

    /// Cached events of every enabled subscription whose cache still matches its URL, with the
    /// current display name applied so renames take effect immediately.
    var icsSubscribedEvents: [HardEvent] {
        var out: [HardEvent] = []
        for sub in enabledICSSubscriptions {
            guard let feed = validICSFeed(for: sub) else { continue }
            let title = icsDisplayName(for: sub)
            for var event in feed.events where event.source == .icsSubscription {
                if event.calendarTitle != title { event.calendarTitle = title }
                out.append(event)
            }
        }
        return out
    }

    /// Non-empty schedules for the next 7 days (Apple Calendar when enabled + ICS + manual).
    var upcomingHardEventDays: [CalendarGapEngine.DaySchedule] {
        CalendarGapEngine.upcomingDays(
            after: now, count: Self.upcomingDayCount,
            from: (calendarIntegrationEnabled ? systemUpcomingEvents : []) + icsSubscribedEvents + data.manualEvents,
            calendar: calendar)
    }

    private func validICSFeed(for sub: CalendarSubscription) -> ICSSubscriptionService.CachedSubscriptionFeed? {
        guard let feed = icsCachedFeeds[sub.id],
              feed.urlString == CalendarSubscription.canonicalURLKey(sub.urlString) else { return nil }
        return feed
    }

    // MARK: CRUD

    /// Adds and immediately syncs a subscription. Returns a friendly error message on failure.
    func addICSSubscription(url rawURL: String, name rawName: String) -> String? {
        guard !isShutDown else { return "应用正在关闭。" }
        guard let normalized = CalendarSubscription.normalizeURL(rawURL) else {
            return rawURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "请先粘贴订阅链接。"
                : "链接格式无效：请粘贴以 https://、http:// 或 webcal:// 开头的 .ics 订阅地址。"
        }
        let key = CalendarSubscription.canonicalURLKey(normalized)
        guard !icsSubscriptions.contains(where: { CalendarSubscription.canonicalURLKey($0.urlString) == key }) else {
            return "这个订阅链接已经添加过了。"
        }
        guard icsSubscriptions.count < CalendarSubscription.maxSubscriptions else {
            return "最多支持添加 \(CalendarSubscription.maxSubscriptions) 个订阅日历。"
        }
        let sub = CalendarSubscription(name: rawName, urlString: normalized, isEnabled: true)
        guard updateSettings({ $0.icsSubscriptions.append(sub) }),
              icsSubscriptions.contains(where: { $0.id == sub.id }) else {
            return "保存订阅失败，请稍后重试。"
        }
        updateICSPeriodicRefresh()
        syncICSSubscription(id: sub.id, userInitiated: true)
        show("已添加订阅，正在同步课表…", .info)
        return nil
    }

    func setICSSubscriptionEnabled(id: UUID, enabled: Bool) {
        guard !isShutDown, let index = icsSubscriptions.firstIndex(where: { $0.id == id }),
              icsSubscriptions[index].isEnabled != enabled,
              updateSettings({ settings in
                  if let i = settings.icsSubscriptions.firstIndex(where: { $0.id == id }) {
                      settings.icsSubscriptions[i].isEnabled = enabled
                  }
              }) else { return }
        if enabled {
            if isICSStale(id: id, now: Date()) { syncICSSubscription(id: id) }
        } else {
            cancelICSSync(id: id)
        }
        updateICSPeriodicRefresh()
        updateIdleClock()
    }

    func renameICSSubscription(id: UUID, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isShutDown, let sub = icsSubscriptions.first(where: { $0.id == id }), sub.name != trimmed else { return }
        updateSettings { settings in
            if let i = settings.icsSubscriptions.firstIndex(where: { $0.id == id }) {
                settings.icsSubscriptions[i].name = trimmed
            }
        }
    }

    func removeICSSubscription(id: UUID) {
        guard !isShutDown, icsSubscriptions.contains(where: { $0.id == id }),
              updateSettings({ $0.icsSubscriptions.removeAll { $0.id == id } }) else { return }
        icsSyncTasks[id]?.cancel()
        icsSyncTasks[id] = nil
        icsCachedFeeds[id] = nil
        icsSyncStates[id] = nil
        icsLastAttemptAt[id] = nil
        let snapshot = icsCachedFeeds
        let service = icsService
        Task {
            await service.removeRawICS(for: id)
            _ = await service.saveCache(snapshot, pruneRaw: true)
        }
        updateICSPeriodicRefresh()
        updateIdleClock()
        show("已移除该课表订阅。", .info)
    }

    // MARK: Sync & periodic refresh

    /// Keeps a low-power periodic refresh loop running whenever at least one subscription is enabled.
    func updateICSPeriodicRefresh() {
        guard !isShutDown, !enabledICSSubscriptions.isEmpty else {
            icsPeriodicRefreshTask?.cancel()
            icsPeriodicRefreshTask = nil
            return
        }
        guard icsPeriodicRefreshTask == nil else { return }
        icsPeriodicRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.icsPeriodicCheckIntervalSeconds))
                guard !Task.isCancelled, let self, !self.isShutDown else { return }
                self.syncAllICSSubscriptions(userInitiated: false, onlyIfStale: true)
            }
        }
    }

    /// Fetches one enabled subscription. Cancels any in-flight sync for the same ID first.
    func syncICSSubscription(id: UUID, userInitiated: Bool = false) {
        guard !isShutDown, let sub = icsSubscriptions.first(where: { $0.id == id }), sub.isEnabled else { return }
        icsSyncTasks[id]?.cancel()
        icsSyncStates[id] = .syncing
        let cached = validICSFeed(for: sub)
        let service = icsService
        icsSyncTasks[id] = Task { [weak self] in
            let result: Result<ICSSubscriptionService.FetchResult, any Error>
            do {
                result = .success(try await service.fetch(sub, cached: cached))
            } catch {
                result = .failure(error)
            }
            guard !Task.isCancelled, let self, !self.isShutDown else { return }
            self.icsSyncTasks[id] = nil
            await self.finishICSSync(requested: sub, result: result, userInitiated: userInitiated)
        }
    }

    func syncAllICSSubscriptions(userInitiated: Bool = false, onlyIfStale: Bool = false) {
        guard !isShutDown else { return }
        let date = Date()
        for sub in enabledICSSubscriptions {
            if onlyIfStale {
                guard icsSyncStates[sub.id] != .syncing, isICSStale(id: sub.id, now: date) else { continue }
            }
            syncICSSubscription(id: sub.id, userInitiated: userInitiated)
        }
    }

    /// Re-expands local raw `.ics` snapshots when the calendar day or system time zone changes (works offline).
    func reparseCachedICSFeedsIfNeeded() {
        guard !isShutDown else { return }
        let currentDayKey = CalendarDayHelper.dateKey(for: now, calendar: calendar)
        let currentTZID = TimeZone.current.identifier
        let service = icsService
        let referenceNow = now
        for sub in enabledICSSubscriptions {
            guard icsSyncStates[sub.id] != .syncing,
                  let cached = validICSFeed(for: sub),
                  cached.parsedDayKey != currentDayKey || cached.parsedTimeZoneID != currentTZID else { continue }
            let id = sub.id
            icsSyncTasks[id]?.cancel()
            icsSyncTasks[id] = Task { [weak self] in
                let rebuilt = try? await service.reparseLocalFeed(cached, subscription: sub, now: referenceNow)
                guard !Task.isCancelled, let self, !self.isShutDown else { return }
                self.icsSyncTasks[id] = nil
                guard let rebuilt,
                      let current = self.icsSubscriptions.first(where: { $0.id == id }), current.isEnabled,
                      CalendarSubscription.canonicalURLKey(current.urlString) == cached.urlString else { return }
                self.icsCachedFeeds[id] = rebuilt
                let saved = await service.saveCache(self.icsCachedFeeds, pruneRaw: false)
                guard !self.isShutDown else { return }
                self.icsSyncStates[id] = .synced(rebuilt.lastSyncedAt, rebuilt.events.count, cached: saved)
                self.updateIdleClock()
            }
        }
    }

    /// Loads `ics-cache.json` at launch (pruning disk ONLY if `records.json` loaded cleanly), then refreshes.
    func loadICSSubscriptionCache(storeLoadedCleanly: Bool) {
        guard !isShutDown else { return }
        let loaded = icsService.loadCacheSync()
        let feeds = prunedICSFeeds(loaded)
        icsCachedFeeds = feeds
        icsSyncStates = feeds.mapValues { .synced($0.lastSyncedAt, $0.events.count, cached: true) }
        if storeLoadedCleanly && feeds.count != loaded.count {
            let service = icsService
            Task { _ = await service.saveCache(feeds, pruneRaw: true) }
        }
        updateICSPeriodicRefresh()
        reparseCachedICSFeedsIfNeeded()
        syncAllICSSubscriptions(userInitiated: false, onlyIfStale: false)
    }

    /// After a backup overwrite: drop in-flight syncs, clear back-off state, prune mismatched caches, then re-sync.
    func reloadICSSubscriptionsAfterRestore() {
        cancelAllICSSyncTasks()
        icsLastAttemptAt.removeAll()
        let loaded = icsService.loadCacheSync()
        let feeds = prunedICSFeeds(icsCachedFeeds.merging(loaded) { current, _ in current })
        icsCachedFeeds = feeds
        icsSyncStates = feeds.mapValues { .synced($0.lastSyncedAt, $0.events.count, cached: true) }
        let service = icsService
        Task { _ = await service.saveCache(feeds, pruneRaw: true) }
        updateICSPeriodicRefresh()
        updateIdleClock()
        syncAllICSSubscriptions(userInitiated: false, onlyIfStale: false)
    }

    func cancelAllICSSyncTasks() {
        icsPeriodicRefreshTask?.cancel()
        icsPeriodicRefreshTask = nil
        for task in icsSyncTasks.values { task.cancel() }
        icsSyncTasks.removeAll()
        for (id, state) in icsSyncStates where state == .syncing { icsSyncStates[id] = restingICSState(for: id) }
    }

    // MARK: Private

    private func cancelICSSync(id: UUID) {
        icsSyncTasks[id]?.cancel()
        icsSyncTasks[id] = nil
        if icsSyncStates[id] == .syncing { icsSyncStates[id] = restingICSState(for: id) }
    }

    private func restingICSState(for id: UUID) -> ICSSyncState {
        guard let feed = icsCachedFeeds[id] else { return .idle }
        return .synced(feed.lastSyncedAt, feed.events.count, cached: true)
    }

    /// Never synced, or last success older than an hour; failures back off for 5 minutes.
    private func isICSStale(id: UUID, now date: Date) -> Bool {
        if case .failed = icsSyncStates[id], let attempt = icsLastAttemptAt[id],
           date.timeIntervalSince(attempt) < 5 * 60, date >= attempt { return false }
        guard let feed = icsCachedFeeds[id] else { return true }
        let age = date.timeIntervalSince(feed.lastSyncedAt)
        return age >= Self.icsStaleInterval || age < 0
    }

    private func prunedICSFeeds(_ feeds: [UUID: ICSSubscriptionService.CachedSubscriptionFeed])
        -> [UUID: ICSSubscriptionService.CachedSubscriptionFeed] {
        var out: [UUID: ICSSubscriptionService.CachedSubscriptionFeed] = [:]
        for sub in icsSubscriptions {
            if let feed = feeds[sub.id], feed.subscriptionID == sub.id,
               feed.urlString == CalendarSubscription.canonicalURLKey(sub.urlString) {
                out[sub.id] = feed
            }
        }
        return out
    }

    private func finishICSSync(requested: CalendarSubscription,
                               result: Result<ICSSubscriptionService.FetchResult, any Error>,
                               userInitiated: Bool) async {
        let id = requested.id
        icsLastAttemptAt[id] = Date()
        guard let current = icsSubscriptions.first(where: { $0.id == id }), current.isEnabled,
              CalendarSubscription.canonicalURLKey(current.urlString)
                == CalendarSubscription.canonicalURLKey(requested.urlString) else {
            if icsSyncStates[id] == .syncing { icsSyncStates[id] = restingICSState(for: id) }
            return
        }

        switch result {
        case .success(.updated(let feed, let rawData)):
            icsCachedFeeds[id] = feed
            let snapshot = icsCachedFeeds
            let service = icsService
            var rawSaved = true
            if let rawData {
                rawSaved = await service.saveRawICS(rawData, for: id)
            }
            let cacheSaved = await service.saveCache(snapshot, pruneRaw: false)
            guard !isShutDown,
                  let stillCurrent = icsSubscriptions.first(where: { $0.id == id }), stillCurrent.isEnabled,
                  CalendarSubscription.canonicalURLKey(stillCurrent.urlString)
                    == CalendarSubscription.canonicalURLKey(requested.urlString) else { return }
            let fullyCached = rawSaved && cacheSaved
            icsSyncStates[id] = .synced(feed.lastSyncedAt, feed.events.count, cached: fullyCached)
            updateIdleClock()
            if userInitiated {
                let title = icsDisplayName(for: stillCurrent)
                if fullyCached {
                    show("已同步「\(title)」（共 \(feed.events.count) 场日程）", .success)
                } else {
                    show("已拉取「\(title)」（共 \(feed.events.count) 场），但本地离线缓存写入失败。", .info)
                }
            }

        case .success(.notModified(let syncedAt, let etag, let lastModified)):
            guard var feed = icsCachedFeeds[id] else {
                icsSyncStates[id] = .idle
                return
            }
            feed.lastSyncedAt = syncedAt
            feed.etag = etag
            feed.lastModified = lastModified
            icsCachedFeeds[id] = feed
            let snapshot = icsCachedFeeds
            let cacheSaved = await icsService.saveCache(snapshot, pruneRaw: false)
            guard !isShutDown,
                  let stillCurrent = icsSubscriptions.first(where: { $0.id == id }), stillCurrent.isEnabled else { return }
            icsSyncStates[id] = .synced(syncedAt, feed.events.count, cached: cacheSaved)
            if userInitiated {
                show("「\(icsDisplayName(for: stillCurrent))」已是最新（共 \(feed.events.count) 场日程）", .info)
            }

        case .failure(let error):
            if ICSSubscriptionService.isCancellation(error) {
                icsSyncStates[id] = restingICSState(for: id)
                return
            }
            // Keep the cached events (offline resilience); only the status reflects the failure.
            let message = error.localizedDescription
            icsSyncStates[id] = .failed(message)
            if userInitiated { show("「\(icsDisplayName(for: current))」同步失败：\(message)", .error) }
        }
    }
}
