import Foundation
import LabForgeCore

/// Errors surfaced while syncing a read-only ICS / webcal subscription.
enum IOSICSSyncError: Error, LocalizedError, Sendable, Equatable {
    case invalidURL
    case insecureHTTPBlocked
    case insecureRedirect
    case httpError(Int)
    case payloadTooLarge
    case network(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "订阅链接无效，请粘贴以 https:// 或 webcal:// 开头的 .ics 地址。"
        case .insecureHTTPBlocked:
            return "iOS 默认禁止明文 http:// 连接（ATS 限制）。请改为 https:// 或 webcal:// 订阅地址。"
        case .insecureRedirect:
            return "订阅链接被重定向到不安全的地址（非 https），已停止同步。"
        case .httpError(let code):
            switch code {
            case 401, 403: return "服务器拒绝访问（HTTP \(code)），请确认订阅链接是否公开或已过期。"
            case 404, 410: return "找不到这个日历（HTTP \(code)），请检查订阅链接。"
            case 500...599: return "日历服务器暂时出错（HTTP \(code)），稍后会自动重试。"
            default: return "同步失败（HTTP \(code)）。"
            }
        case .payloadTooLarge:
            return ICSParserError.payloadTooLarge.errorDescription ?? "日历文件过大。"
        case .network(let message):
            return message
        }
    }
}

/// Serializes all disk reads/writes for `ics-cache.json` and per-feed raw `.ics` snapshots off the main actor.
private actor IOSICSCacheStore {
    let cacheFileURL: URL
    let rawDirectoryURL: URL

    init(cacheFileURL: URL) {
        self.cacheFileURL = cacheFileURL
        self.rawDirectoryURL = cacheFileURL.deletingLastPathComponent().appendingPathComponent("ics-feeds", isDirectory: true)
    }

    func rawFileURL(for id: UUID) -> URL {
        rawDirectoryURL.appendingPathComponent("\(id.uuidString).ics")
    }

    func hasRawICS(for id: UUID) -> Bool {
        FileManager.default.fileExists(atPath: rawFileURL(for: id).path)
    }

    func loadRawICS(for id: UUID) -> Data? {
        try? Data(contentsOf: rawFileURL(for: id))
    }

    func saveRawICS(_ data: Data, for id: UUID) -> Bool {
        do {
            try FileManager.default.createDirectory(at: rawDirectoryURL, withIntermediateDirectories: true)
            try data.write(to: rawFileURL(for: id), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    func removeRawICS(for id: UUID) {
        try? FileManager.default.removeItem(at: rawFileURL(for: id))
    }

    func pruneRawICS(keeping ids: Set<UUID>) {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: rawDirectoryURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return }
        let keepNames = Set(ids.map { "\($0.uuidString).ics" })
        for url in entries where url.pathExtension.lowercased() == "ics" && !keepNames.contains(url.lastPathComponent) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    func loadCache() -> [UUID: IOSICSSubscriptionService.CachedSubscriptionFeed] {
        IOSICSSubscriptionService.readCacheSync(from: cacheFileURL)
    }

    func saveCache(_ feeds: [UUID: IOSICSSubscriptionService.CachedSubscriptionFeed], pruneRaw: Bool) -> Bool {
        let ok = IOSICSSubscriptionService.writeCacheSync(feeds, to: cacheFileURL)
        if pruneRaw { pruneRawICS(keeping: Set(feeds.keys)) }
        return ok
    }
}

/// Fetches, parses and caches read-only ICS subscriptions (Swift 6 compatible, off-main-actor I/O & parse).
///
/// All state is immutable (`let`) and `Sendable`. The disk cache (`ics-cache.json`) and raw `.ics`
/// snapshots (`ics-feeds/<uuid>.ics`) live next to `records.json` and are never part of backups.
final class IOSICSSubscriptionService: Sendable {

    /// Last successfully parsed snapshot of one subscription feed.
    struct CachedSubscriptionFeed: Codable, Sendable, Equatable {
        var subscriptionID: UUID
        /// `CalendarSubscription.canonicalURLKey` of the configured subscription URL at fetch time.
        var urlString: String
        /// `CalendarSubscription.canonicalURLKey` of the final HTTP response URL (for safe 304 matching).
        var finalURLString: String?
        /// Parsed `X-WR-CALNAME`.
        var calendarName: String?
        var etag: String?
        var lastModified: String?
        var lastSyncedAt: Date
        /// `yyyy-MM-dd` in local calendar when `events` were expanded.
        var parsedDayKey: String?
        /// `TimeZone.current.identifier` when `events` were expanded.
        var parsedTimeZoneID: String?
        var events: [HardEvent]
    }

    enum FetchResult: Sendable, Equatable {
        case updated(CachedSubscriptionFeed, rawData: Data?)
        case notModified(syncedAt: Date, etag: String?, lastModified: String?)
    }

    static let userAgent = "LabForge/1.4 (iOS)"
    static let acceptHeader = "text/calendar, text/plain;q=0.9, */*;q=0.1"

    let cacheFileURL: URL
    private let cacheStore: IOSICSCacheStore
    private let redirectGuard: IOSICSRedirectGuard
    private let session: URLSession

    /// `~/Library/Application Support/LabForge/ics-cache.json`
    static var defaultCacheFileURL: URL {
        LabPersistenceStore.defaultFileURL.deletingLastPathComponent().appendingPathComponent("ics-cache.json")
    }

    init(cacheFileURL: URL = IOSICSSubscriptionService.defaultCacheFileURL) {
        self.cacheFileURL = cacheFileURL
        self.cacheStore = IOSICSCacheStore(cacheFileURL: cacheFileURL)
        let guardDelegate = IOSICSRedirectGuard()
        self.redirectGuard = guardDelegate
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        self.session = URLSession(configuration: config, delegate: guardDelegate, delegateQueue: nil)
    }

    func shutdown() {
        session.invalidateAndCancel()
    }

    // MARK: Disk cache

    /// Fast synchronous read at startup before any async writes begin.
    func loadCacheSync() -> [UUID: CachedSubscriptionFeed] {
        Self.readCacheSync(from: cacheFileURL)
    }

    func loadCache() async -> [UUID: CachedSubscriptionFeed] {
        await cacheStore.loadCache()
    }

    @discardableResult
    func saveCache(_ feeds: [UUID: CachedSubscriptionFeed], pruneRaw: Bool = false) async -> Bool {
        await cacheStore.saveCache(feeds, pruneRaw: pruneRaw)
    }

    @discardableResult
    func saveRawICS(_ data: Data, for id: UUID) async -> Bool {
        await cacheStore.saveRawICS(data, for: id)
    }

    func removeRawICS(for id: UUID) async {
        await cacheStore.removeRawICS(for: id)
    }

    /// Re-expands a cached raw `.ics` file for the current day and time zone (offline-safe).
    func reparseLocalFeed(_ cached: CachedSubscriptionFeed, subscription: CalendarSubscription,
                          now: Date = Date()) async throws -> CachedSubscriptionFeed? {
        guard let raw = await cacheStore.loadRawICS(for: subscription.id) else { return nil }
        let parsed = try await parseOffMain(raw, subscriptionID: subscription.id,
                                            fallbackName: subscription.name, referenceDate: now)
        let tzID = TimeZone.current.identifier
        let dayKey = CalendarDayHelper.dateKey(for: now, calendar: .current)
        return CachedSubscriptionFeed(
            subscriptionID: subscription.id,
            urlString: cached.urlString,
            finalURLString: cached.finalURLString,
            calendarName: parsed.calendarName,
            etag: cached.etag,
            lastModified: cached.lastModified,
            lastSyncedAt: cached.lastSyncedAt,
            parsedDayKey: dayKey,
            parsedTimeZoneID: tzID,
            events: parsed.events
        )
    }

    // MARK: Network

    /// Downloads (with a 5 MB streaming cap) and parses one subscription off the main actor.
    /// Swift 6.0 compatible (no `@concurrent`). Throws `CancellationError` when cancelled.
    nonisolated func fetch(_ subscription: CalendarSubscription, cached: CachedSubscriptionFeed?,
                           ignoreConditionalCache: Bool = false) async throws -> FetchResult {
        guard let normalized = CalendarSubscription.normalizeURL(subscription.urlString),
              let url = URL(string: normalized), Self.isWebScheme(url) else { throw IOSICSSyncError.invalidURL }
        if url.scheme?.lowercased() == "http" {
            throw IOSICSSyncError.insecureHTTPBlocked
        }
        let canonical = CalendarSubscription.canonicalURLKey(normalized)

        // Only attach conditional validators when the cached URL matches AND we have the raw .ics on disk
        // so a 304 can always re-expand cleanly if the day window or time zone changes.
        let hasRawSnapshot = cached != nil ? await cacheStore.hasRawICS(for: subscription.id) : false
        let conditional: CachedSubscriptionFeed? = {
            guard !ignoreConditionalCache, hasRawSnapshot, let cached, cached.urlString == canonical else { return nil }
            let hasValidator = (cached.etag?.isEmpty == false) || (cached.lastModified?.isEmpty == false)
            return hasValidator ? cached : nil
        }()
        let expectedConditionalURL = conditional.map { $0.finalURLString ?? $0.urlString }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(Self.acceptHeader, forHTTPHeaderField: "Accept")
        let initialOrigin = Self.originKey(url)
        let canSendConditionalInitially = conditional != nil && (expectedConditionalURL == nil || expectedConditionalURL == canonical)
        if canSendConditionalInitially, let conditional {
            if let etag = conditional.etag, !etag.isEmpty { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
            if let modified = conditional.lastModified, !modified.isEmpty {
                request.setValue(modified, forHTTPHeaderField: "If-Modified-Since")
            }
        }

        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        let tracker = IOSICSRedirectTracker(initialOrigin: initialOrigin,
                                      expectedFinalURL: expectedConditionalURL,
                                      conditionalHeadersActive: canSendConditionalInitially)
        do {
            (bytes, response) = try await session.bytes(for: request, delegate: tracker)
        } catch {
            throw Self.map(error)
        }
        guard let http = response as? HTTPURLResponse else { throw IOSICSSyncError.network("服务器返回了无法识别的响应。") }
        let finalURL = http.url ?? response.url ?? url
        if !Self.isWebScheme(finalURL) { throw IOSICSSyncError.insecureRedirect }
        let finalCanonical = CalendarSubscription.canonicalURLKey(finalURL.absoluteString)

        let etag = Self.header("ETag", in: http)
        let lastModified = Self.header("Last-Modified", in: http)

        if http.statusCode == 304, let conditional, tracker.didSendConditionalHeaders,
           (conditional.finalURLString ?? conditional.urlString) == finalCanonical {
            let now = Date()
            let currentDayKey = CalendarDayHelper.dateKey(for: now, calendar: .current)
            let currentTZID = TimeZone.current.identifier
            if conditional.parsedDayKey != currentDayKey || conditional.parsedTimeZoneID != currentTZID {
                if let raw = await cacheStore.loadRawICS(for: subscription.id) {
                    let parsed = try await parseOffMain(raw, subscriptionID: subscription.id,
                                                        fallbackName: subscription.name, referenceDate: now)
                    let refreshed = CachedSubscriptionFeed(
                        subscriptionID: subscription.id,
                        urlString: canonical,
                        finalURLString: finalCanonical,
                        calendarName: parsed.calendarName,
                        etag: etag ?? conditional.etag,
                        lastModified: lastModified ?? conditional.lastModified,
                        lastSyncedAt: now,
                        parsedDayKey: currentDayKey,
                        parsedTimeZoneID: currentTZID,
                        events: parsed.events
                    )
                    return .updated(refreshed, rawData: nil)
                }
            }
            return .notModified(syncedAt: now, etag: etag ?? conditional.etag,
                                lastModified: lastModified ?? conditional.lastModified)
        }

        // A refused redirect hands back the 3xx response itself.
        if (300...399).contains(http.statusCode), http.statusCode != 304,
           http.value(forHTTPHeaderField: "Location") != nil {
            throw IOSICSSyncError.insecureRedirect
        }
        guard (200...299).contains(http.statusCode) else { throw IOSICSSyncError.httpError(http.statusCode) }

        let limit = ICSParser.maxInputBytes
        if http.expectedContentLength > Int64(limit) { throw IOSICSSyncError.payloadTooLarge }
        var data = Data()
        if http.expectedContentLength > 0 { data.reserveCapacity(Int(http.expectedContentLength)) }
        do {
            var chunk = [UInt8]()
            chunk.reserveCapacity(64 * 1024)
            for try await byte in bytes {
                chunk.append(byte)
                if chunk.count == 64 * 1024 {
                    try Task.checkCancellation()
                    guard data.count + chunk.count <= limit else { throw IOSICSSyncError.payloadTooLarge }
                    data.append(contentsOf: chunk)
                    chunk.removeAll(keepingCapacity: true)
                }
            }
            guard data.count + chunk.count <= limit else { throw IOSICSSyncError.payloadTooLarge }
            data.append(contentsOf: chunk)
        } catch let error as IOSICSSyncError {
            throw error
        } catch {
            throw Self.map(error)
        }
        try Task.checkCancellation()

        let now = Date()
        let parsed = try await parseOffMain(data, subscriptionID: subscription.id,
                                            fallbackName: subscription.name, referenceDate: now)
        try Task.checkCancellation()
        let feed = CachedSubscriptionFeed(
            subscriptionID: subscription.id,
            urlString: canonical,
            finalURLString: finalCanonical,
            calendarName: parsed.calendarName,
            etag: etag,
            lastModified: lastModified,
            lastSyncedAt: now,
            parsedDayKey: CalendarDayHelper.dateKey(for: now, calendar: .current),
            parsedTimeZoneID: TimeZone.current.identifier,
            events: parsed.events
        )
        return .updated(feed, rawData: data)
    }

    /// Runs `ICSParser.parse` on a background utility task and propagates parent cancellation cleanly.
    private nonisolated func parseOffMain(_ data: Data, subscriptionID: UUID, fallbackName: String,
                                          referenceDate: Date) async throws -> ParsedICSCalendar {
        let task = Task.detached(priority: .utility) { () throws -> ParsedICSCalendar in
            do {
                return try ICSParser.parse(data, subscriptionID: subscriptionID,
                                           fallbackCalendarTitle: fallbackName,
                                           referenceDate: referenceDate,
                                           defaultTimeZone: .current,
                                           calendar: .current,
                                           isCancelled: { Task.isCancelled })
            } catch ICSParserError.payloadTooLarge {
                throw IOSICSSyncError.payloadTooLarge
            }
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// `true` for `CancellationError` / `URLError.cancelled`, which should never surface as an error banner.
    static func isCancellation(_ error: any Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        return false
    }

    // MARK: Helpers

    fileprivate static func isWebScheme(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    fileprivate static func originKey(_ url: URL) -> String {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: true),
              let scheme = c.scheme?.lowercased(), let host = c.host?.lowercased() else { return "" }
        let port = c.port ?? (scheme == "https" ? 443 : 80)
        return "\(scheme)://\(host):\(port)"
    }

    private static func header(_ name: String, in response: HTTPURLResponse) -> String? {
        guard let value = response.value(forHTTPHeaderField: name)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return value
    }

    private static func map(_ error: any Error) -> any Error {
        if isCancellation(error) { return CancellationError() }
        guard let urlError = error as? URLError else { return error }
        switch urlError.code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
            return IOSICSSyncError.network("网络不可用，已保留上次同步的课表。")
        case .timedOut:
            return IOSICSSyncError.network("连接超时，已保留上次同步的课表。")
        case .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost:
            return IOSICSSyncError.network("无法连接到日历服务器，请检查链接或网络。")
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .clientCertificateRejected:
            return IOSICSSyncError.network("安全连接失败（证书无效），已停止同步。")
        case .unsupportedURL, .badURL:
            return IOSICSSyncError.invalidURL
        case .redirectToNonExistentLocation, .httpTooManyRedirects:
            return IOSICSSyncError.network("订阅链接重定向异常，请检查链接。")
        default:
            return IOSICSSyncError.network("同步失败：\(urlError.localizedDescription)")
        }
    }

    // MARK: Serialization helpers

    fileprivate static func readCacheSync(from url: URL) -> [UUID: CachedSubscriptionFeed] {
        guard let data = try? Data(contentsOf: url),
              let file = try? makeDecoder().decode(CacheFile.self, from: data) else { return [:] }
        var out: [UUID: CachedSubscriptionFeed] = [:]
        for entry in file.feeds {
            guard let feed = entry.value else { continue }
            var cleaned = feed
            cleaned.events = feed.events.filter { $0.source == .icsSubscription }
            out[feed.subscriptionID] = cleaned
        }
        return out
    }

    fileprivate static func writeCacheSync(_ feeds: [UUID: CachedSubscriptionFeed], to url: URL) -> Bool {
        let file = CacheFile(version: 1, feeds: feeds.values
            .sorted { $0.subscriptionID.uuidString < $1.subscriptionID.uuidString }
            .map { LossyFeed(value: $0) })
        do {
            let data = try makeEncoder().encode(file)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private struct CacheFile: Codable {
        var version: Int
        var feeds: [LossyFeed]
    }

    /// One corrupt feed never drops the others.
    private struct LossyFeed: Codable {
        var value: CachedSubscriptionFeed?
        init(value: CachedSubscriptionFeed) { self.value = value }
        init(from decoder: Decoder) throws { value = try? CachedSubscriptionFeed(from: decoder) }
        func encode(to encoder: Encoder) throws { try value?.encode(to: encoder) }
    }

    /// ISO 8601 with milliseconds, matching `LabPersistenceStore`.
    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, enc in
            var c = enc.singleValueContainer()
            try c.encode(date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
        }
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { dec in
            let c = try dec.singleValueContainer()
            let string = try c.decode(String.self)
            if let d = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(string) { return d }
            if let d = try? Date.ISO8601FormatStyle().parse(string) { return d }
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Invalid ISO 8601 date: \(string)")
        }
        return decoder
    }
}

/// Session-level fallback redirect guard (refuses non-http(s) and HTTPS → HTTP downgrades).
private final class IOSICSRedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        guard let target = request.url, IOSICSSubscriptionService.isWebScheme(target) else { return nil }
        let origin = (response.url ?? task.originalRequest?.url)?.scheme?.lowercased()
        if origin == "https" && target.scheme?.lowercased() == "http" { return nil }
        return request
    }
}

/// Per-request redirect delegate: refuses unsafe redirects AND strips conditional cache headers
/// (`If-None-Match` / `If-Modified-Since`) whenever a redirect crosses origins or moves away from
/// the previously validated final resource URL.
private final class IOSICSRedirectTracker: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let initialOrigin: String
    private let expectedFinalURL: String?
    private var conditionalActive: Bool

    init(initialOrigin: String, expectedFinalURL: String?, conditionalHeadersActive: Bool) {
        self.initialOrigin = initialOrigin
        self.expectedFinalURL = expectedFinalURL
        self.conditionalActive = conditionalHeadersActive
    }

    var didSendConditionalHeaders: Bool {
        lock.withLock { conditionalActive }
    }

    private func clearConditionalHeadersFlag() {
        lock.withLock { conditionalActive = false }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        guard let target = request.url, IOSICSSubscriptionService.isWebScheme(target) else { return nil }
        let originScheme = (response.url ?? task.originalRequest?.url)?.scheme?.lowercased()
        if originScheme == "https" && target.scheme?.lowercased() == "http" { return nil }

        var next = request
        let targetOrigin = IOSICSSubscriptionService.originKey(target)
        let targetCanonical = CalendarSubscription.canonicalURLKey(target.absoluteString)
        let crossOrigin = targetOrigin != initialOrigin
        let differentResource = expectedFinalURL != nil && targetCanonical != expectedFinalURL
        if crossOrigin || differentResource {
            next.setValue(nil, forHTTPHeaderField: "If-None-Match")
            next.setValue(nil, forHTTPHeaderField: "If-Modified-Since")
            clearConditionalHeadersFlag()
        }
        return next
    }
}
