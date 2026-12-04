import Foundation

/// A read-only ICS / webcal URL calendar subscription (e.g. a university course timetable feed).
///
/// `urlString` is normalized with `normalizeURL(_:)` (`webcal://` → `https://`, http/https only).
/// Decoding requires a valid `id` and a valid URL; `name` defaults to `""` and `isEnabled` to `true`,
/// so a corrupt array element fails on its own and is skipped by lossy collection decoding.
public struct CalendarSubscription: Codable, Sendable, Equatable, Hashable, Identifiable {
    public static let maxSubscriptions = 20
    public static let defaultName = "课表订阅"

    public var id: UUID
    /// User-facing name, always trimmed. May be empty — see `effectiveName`.
    public var name: String {
        didSet {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed != name { name = trimmed }
        }
    }
    /// Normalized absolute http(s) URL string; falls back to the trimmed input when it cannot be normalized.
    public var urlString: String {
        didSet {
            let cleaned = Self.cleanedURLString(urlString)
            if cleaned != urlString { urlString = cleaned }
        }
    }
    public var isEnabled: Bool

    public init(id: UUID = UUID(), name: String = "", urlString: String, isEnabled: Bool = true) {
        self.id = id
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.urlString = Self.cleanedURLString(urlString)
        self.isEnabled = isEnabled
    }

    /// `URL` for `urlString` when it is a valid http(s) URL.
    public var url: URL? {
        guard let normalized = Self.normalizeURL(urlString) else { return nil }
        return URL(string: normalized)
    }

    /// Trimmed `name`, else the valid URL's host (or last path component), else `"课表订阅"`.
    public var effectiveName: String {
        if !name.isEmpty { return name }
        if let normalized = Self.normalizeURL(urlString), let components = URLComponents(string: normalized) {
            if let host = components.host, !host.isEmpty { return host }
            let last = (components.path as NSString).lastPathComponent
            if !last.isEmpty, last != "/" { return last }
        }
        return Self.defaultName
    }

    // MARK: URL normalization

    /// Normalizes a pasted subscription URL. Trims whitespace, maps `webcal://` / `webcals://` to
    /// `https://`, and accepts only `http` / `https` URLs with a non-empty host. Returns `nil` otherwise
    /// (`file://`, `javascript:`, `data:`, malformed input…).
    public static func normalizeURL(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let lower = text.lowercased()
        for prefix in ["webcals://", "webcal://"] where lower.hasPrefix(prefix) {
            text = "https://" + text.dropFirst(prefix.count)
            break
        }
        guard !text.contains(where: { $0.isWhitespace }),
              var components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = components.host?.trimmingCharacters(in: .whitespacesAndNewlines), !host.isEmpty,
              !host.contains(where: { $0.isWhitespace })
        else { return nil }
        components.scheme = scheme
        guard let normalized = components.url?.absoluteString else { return nil }
        return normalized
    }

    /// Deduplication key: normalized URL with lowercased scheme + host, default ports (`:80` / `:443`)
    /// and fragments stripped, and an empty path normalized to `"/"` (path / query case preserved).
    /// Falls back to the trimmed input when it cannot be normalized.
    public static func canonicalURLKey(_ raw: String) -> String {
        guard let normalized = normalizeURL(raw), var components = URLComponents(string: normalized) else {
            return raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let scheme = components.scheme?.lowercased()
        components.scheme = scheme
        components.host = components.host?.lowercased()
        if (scheme == "http" && components.port == 80) || (scheme == "https" && components.port == 443) {
            components.port = nil
        }
        components.fragment = nil
        if components.percentEncodedPath.isEmpty {
            components.percentEncodedPath = "/"
        }
        return components.url?.absoluteString ?? normalized
    }

    static func cleanedURLString(_ raw: String) -> String {
        normalizeURL(raw) ?? raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Codable

    private enum CodingKeys: String, CodingKey {
        case id, name, urlString, isEnabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(UUID.self, forKey: .id)
        let raw = try c.decode(String.self, forKey: .urlString)
        guard let normalized = Self.normalizeURL(raw) else {
            throw DecodingError.dataCorruptedError(forKey: .urlString, in: c,
                                                   debugDescription: "Invalid subscription URL")
        }
        self.init(
            id: id,
            name: (try? c.decodeIfPresent(String.self, forKey: .name)) ?? "",
            urlString: normalized,
            isEnabled: (try? c.decodeIfPresent(Bool.self, forKey: .isEnabled)) ?? true
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(urlString, forKey: .urlString)
        try c.encode(isEnabled, forKey: .isEnabled)
    }
}
