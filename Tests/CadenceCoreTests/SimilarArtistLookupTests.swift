import Testing
import Foundation
@testable import CadenceCore

@Suite("Similar artists from Deezer")
struct SimilarArtistLookupTests {

    private final class StubSource: SimilarArtistSource, @unchecked Sendable {
        let lock = NSLock()
        var calls = 0
        var result: Result<[ExternalSimilarArtist], SimilarArtistError>
        let isConfigured: Bool

        init(_ result: Result<[ExternalSimilarArtist], SimilarArtistError>,
             configured: Bool = true) {
            self.result = result
            self.isConfigured = configured
        }

        func similarArtists(to artist: String) async throws -> [ExternalSimilarArtist] {
            lock.withLock { calls += 1 }
            return try result.get()
        }
    }

    private let beck = [ExternalSimilarArtist(name: "Beck", match: 0.8)]

    @Test("Parses ids and names from a Deezer list")
    func parse() throws {
        let json = """
            {"data": [
                {"id": 664, "name": "Jeff Buckley", "type": "artist"},
                {"id": 1158, "name": "Blur", "type": "artist"},
                {"id": 3, "name": ""}
            ], "total": 3}
            """
        #expect(try DeezerSimilarArtists.parseArtists(Data(json.utf8)) == [
            .init(id: 664, name: "Jeff Buckley"), .init(id: 1158, name: "Blur"),
        ])
    }

    @Test("'No data' is an empty answer; the quota is transient; others are rejected")
    func parseErrors() throws {
        func error(_ code: Int) -> Data {
            Data(#"{"error": {"type": "X", "message": "nope", "code": \#(code)}}"#.utf8)
        }
        #expect(try DeezerSimilarArtists.parseArtists(error(800)) == [])
        #expect(throws: SimilarArtistError.transient("Deezer error 4")) {
            try DeezerSimilarArtists.parseArtists(error(4))
        }
        #expect(throws: SimilarArtistError.rejected("nope")) {
            try DeezerSimilarArtists.parseArtists(error(500))
        }
        #expect(throws: SimilarArtistError.malformedResponse) {
            try DeezerSimilarArtists.parseArtists(Data("<html>".utf8))
        }
    }

    @Test("The search result with the same folded name wins over Deezer's first pick")
    func bestMatch() {
        let results: [DeezerSimilarArtists.Artist] = [
            .init(id: 1, name: "Bjorn"), .init(id: 2, name: "Björk"),
        ]
        #expect(DeezerSimilarArtists.bestMatch(for: "bjork", in: results)?.id == 2)
        #expect(DeezerSimilarArtists.bestMatch(for: "Bjrk", in: results)?.id == 1)
        #expect(DeezerSimilarArtists.bestMatch(for: "Anyone", in: []) == nil)
    }

    @Test("Order becomes a match from 1 down to 1/n")
    func ranked() {
        let artists = DeezerSimilarArtists.ranked(["A", "B", "C", "D"])
        #expect(artists.map(\.match) == [1, 0.75, 0.5, 0.25])
        #expect(DeezerSimilarArtists.ranked([]).isEmpty)
    }

    @Test("A fresh cached answer is used without asking again")
    func cacheHit() async {
        let source = StubSource(.success(beck))
        let lookup = SimilarArtistLookup(source: source, cache: InMemorySimilarArtistCache())
        #expect(await lookup.similarArtists(to: "Radiohead") == beck)
        #expect(await lookup.similarArtists(to: "radiohead") == beck)
        #expect(source.calls == 1)
    }

    @Test("A stale answer is refetched, and kept when the refetch fails")
    func staleFallback() async throws {
        let cache = InMemorySimilarArtistCache()
        try await cache.storeSimilarArtists(beck, forKey: "radiohead",
                                            fetchedAt: Date(timeIntervalSince1970: 0))
        let source = StubSource(.failure(.transient("offline")))
        let lookup = SimilarArtistLookup(source: source, cache: cache, maxAge: 60)
        #expect(await lookup.similarArtists(to: "Radiohead") == beck)
        #expect(source.calls == 1)
    }

    @Test("A failed fetch is not cached, so the next one asks again")
    func failureNotCached() async {
        let source = StubSource(.failure(.transient("offline")))
        let lookup = SimilarArtistLookup(source: source, cache: InMemorySimilarArtistCache())
        #expect(await lookup.similarArtists(to: "Radiohead").isEmpty)
        #expect(await lookup.similarArtists(to: "Radiohead").isEmpty)
        #expect(source.calls == 2)
    }

    @Test("An unconfigured source is never called")
    func unconfigured() async {
        let source = StubSource(.success(beck), configured: false)
        let lookup = SimilarArtistLookup(source: source, cache: InMemorySimilarArtistCache())
        #expect(await lookup.similarArtists(to: "Radiohead").isEmpty)
        #expect(source.calls == 0)
    }

    @Test("Clearing the cache makes the next lookup ask Deezer again")
    func clearCache() async {
        let source = StubSource(.success(beck))
        let lookup = SimilarArtistLookup(source: source, cache: InMemorySimilarArtistCache())
        _ = await lookup.similarArtists(to: "Radiohead")
        #expect(await lookup.cachedCount() == 1)
        try? await lookup.clearCache()
        #expect(await lookup.cachedCount() == 0)
        _ = await lookup.similarArtists(to: "Radiohead")
        #expect(source.calls == 2)
    }
}
