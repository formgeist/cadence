import Foundation

/// Somewhere outside the library that knows which artists are alike.
public protocol SimilarArtistSource: Sendable {
    /// False when the build carries no credentials, so the setting that uses
    /// it can say so instead of failing quietly on every page.
    var isConfigured: Bool { get }
    func similarArtists(to artist: String) async throws -> [ExternalSimilarArtist]
}

/// Deezer's related artists. Two public, keyless requests: a search turns
/// the name into Deezer's artist id, then `artist/{id}/related` lists up to
/// twenty artists, most alike first. No account and no API key, so it is
/// always configured.
///
/// Replaced Last.fm's `artist.getSimilar` once Last.fm began answering every
/// read method with error 33, "Pro Required".
public struct DeezerSimilarArtists: SimilarArtistSource {
    private let session: URLSession
    private let base = URL(string: "https://api.deezer.com/")!
    /// How many search results to look through for the exact name before
    /// settling for Deezer's best guess.
    private let searchLimit = 10

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public var isConfigured: Bool { true }

    public func similarArtists(to artist: String) async throws -> [ExternalSimilarArtist] {
        let found = try Self.parseArtists(
            await get("search/artist", ["q": artist, "limit": String(searchLimit)]))
        guard let match = Self.bestMatch(for: artist, in: found) else { return [] }
        let related = try Self.parseArtists(
            await get("artist/\(match.id)/related", ["limit": "20"]))
        return Self.ranked(related.map(\.name))
    }

    private func get(_ path: String, _ query: [String: String]) async throws -> Data {
        var components = URLComponents(url: base.appendingPathComponent(path),
                                       resolvingAgainstBaseURL: false)!
        components.queryItems = query.sorted { $0.key < $1.key }
            .map { URLQueryItem(name: $0.key, value: $0.value) }
        // URLComponents leaves `+` alone, and the server reads it as a space:
        // "Florence + the Machine" would search for "Florence   the Machine".
        components.percentEncodedQuery = components.percentEncodedQuery?
            .replacingOccurrences(of: "+", with: "%2B")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(from: components.url!)
        } catch {
            throw SimilarArtistError.transient(error.localizedDescription)
        }
        if let http = response as? HTTPURLResponse, http.statusCode >= 500 {
            throw SimilarArtistError.transient("Deezer returned \(http.statusCode).")
        }
        return data
    }

    struct Artist: Equatable {
        var id: Int
        var name: String
    }

    /// `{"data": [{"id": 399, "name": "Radiohead", …}, …], "total": 20}`, the
    /// shape of both the search and the related list. Errors come back with a
    /// 200 as `{"error": {"type": "…", "message": "…", "code": 800}}`. Code
    /// 800, "no data", is an answer — Deezer has nothing — so it parses to an
    /// empty list that can be cached like any other.
    static func parseArtists(_ data: Data) throws -> [Artist] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SimilarArtistError.malformedResponse
        }
        if let error = json["error"] as? [String: Any] {
            let code = error["code"] as? Int ?? 0
            switch code {
            case 800: return []
            // 4 is the quota (50 requests every 5 seconds); 700 "service busy".
            case 4, 700: throw SimilarArtistError.transient("Deezer error \(code)")
            default:
                throw SimilarArtistError.rejected(error["message"] as? String ?? "Deezer error \(code)")
            }
        }
        guard let rows = json["data"] as? [[String: Any]] else {
            throw SimilarArtistError.malformedResponse
        }
        return rows.compactMap { row in
            guard let id = row["id"] as? Int,
                  let name = row["name"] as? String, !name.isEmpty else { return nil }
            return Artist(id: id, name: name)
        }
    }

    /// The search result whose name folds to the same key as the one asked
    /// about, so "Bjork" finds "Björk"; failing that, Deezer's own first pick,
    /// which copes with a misspelling.
    static func bestMatch(for name: String, in results: [Artist]) -> Artist? {
        let key = Similarity.key(for: name)
        return results.first { Similarity.key(for: $0.name) == key } ?? results.first
    }

    /// Deezer gives an order but no score. The first artist matches 1, and
    /// each one after it a step less, down to 1/n for the last.
    static func ranked(_ names: [String]) -> [ExternalSimilarArtist] {
        let count = Double(names.count)
        return names.enumerated().map { index, name in
            ExternalSimilarArtist(name: name, match: (count - Double(index)) / count)
        }
    }
}

public enum SimilarArtistError: Error, Equatable {
    case notConfigured
    /// Network down, rate limited, service hiccup — worth trying again later,
    /// and never cached.
    case transient(String)
    case rejected(String)
    case malformedResponse
}

// MARK: - Cache

/// Remembers outside answers so opening an artist twice asks once. Keyed by
/// `Similarity.key(for:)`.
public protocol SimilarArtistCache: Sendable {
    func cachedSimilarArtists(forKey key: String) async throws
        -> (artists: [ExternalSimilarArtist], fetchedAt: Date)?
    func storeSimilarArtists(_ artists: [ExternalSimilarArtist], forKey key: String,
                             fetchedAt: Date) async throws
    /// How many artists have an answer stored, for Preferences to report.
    func similarArtistCacheCount() async throws -> Int
    /// Forgets every stored answer, so each artist is asked about afresh the
    /// next time its page opens.
    func clearSimilarArtistCache() async throws
}

public final class InMemorySimilarArtistCache: SimilarArtistCache, @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: ([ExternalSimilarArtist], Date)] = [:]

    public init() {}

    public func cachedSimilarArtists(forKey key: String) async throws
        -> (artists: [ExternalSimilarArtist], fetchedAt: Date)? {
        lock.withLock { entries[key].map { ($0.0, $0.1) } }
    }

    public func storeSimilarArtists(_ artists: [ExternalSimilarArtist], forKey key: String,
                                    fetchedAt: Date) async throws {
        lock.withLock { entries[key] = (artists, fetchedAt) }
    }

    public func similarArtistCacheCount() async throws -> Int {
        lock.withLock { entries.count }
    }

    public func clearSimilarArtistCache() async throws {
        lock.withLock { entries.removeAll() }
    }
}

// MARK: - Lookup

/// The cache in front of the source: a fresh cached answer is used as is, a
/// stale one is refetched, and a failed fetch falls back to the stale answer
/// (or nothing) rather than surfacing an error on an artist page.
public actor SimilarArtistLookup {
    private let source: any SimilarArtistSource
    private let cache: any SimilarArtistCache
    private let maxAge: TimeInterval
    private let now: @Sendable () -> Date
    /// One request per artist at a time: the artist page and the album page
    /// below it can both ask while the first answer is in flight.
    private var inFlight: [String: Task<[ExternalSimilarArtist], Never>] = [:]

    /// Thirty days. Who sounds like whom moves slowly.
    public static let defaultMaxAge: TimeInterval = 30 * 24 * 60 * 60

    public init(source: any SimilarArtistSource, cache: any SimilarArtistCache,
                maxAge: TimeInterval = SimilarArtistLookup.defaultMaxAge,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.source = source
        self.cache = cache
        self.maxAge = maxAge
        self.now = now
    }

    public nonisolated var isConfigured: Bool { source.isConfigured }

    public func cachedCount() async -> Int {
        (try? await cache.similarArtistCacheCount()) ?? 0
    }

    /// Drops every cached answer rather than refetching them all: asking
    /// Deezer about hundreds of artists at once would run into its rate
    /// limit, and most of them may never be opened again. Each one is asked
    /// again the next time its page opens. A fetch already in flight still
    /// lands, which is fine — it is a fresh answer.
    public func clearCache() async throws {
        try await cache.clearSimilarArtistCache()
    }

    public func similarArtists(to artist: String) async -> [ExternalSimilarArtist] {
        let key = Similarity.key(for: artist)
        guard !key.isEmpty else { return [] }
        if let running = inFlight[key] { return await running.value }
        let task = Task { await fetch(artist, key: key) }
        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil
        return result
    }

    private func fetch(_ artist: String, key: String) async -> [ExternalSimilarArtist] {
        let cached = try? await cache.cachedSimilarArtists(forKey: key)
        if let cached, now().timeIntervalSince(cached.fetchedAt) < maxAge {
            return cached.artists
        }
        guard source.isConfigured else { return cached?.artists ?? [] }
        do {
            let fresh = try await source.similarArtists(to: artist)
            try? await cache.storeSimilarArtists(fresh, forKey: key, fetchedAt: now())
            return fresh
        } catch {
            return cached?.artists ?? []
        }
    }
}
