import Testing
import Foundation
import CadenceCore
import CadenceLibrary
import CadenceServer
import CadenceRemote
@testable import CadenceLocal

/// A store on disk with two songs (one with a real file), a cover, a
/// playlist and a like: enough for every kind of answer to have something in
/// it.
final class LocalFixture: Sendable {
    let directory: URL
    let store: SQLiteLibraryStore
    let artwork: DiskArtworkStore
    let audio: Data
    let cover: Data
    let coverID: Artwork.ID

    init() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cadence-local-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        // Large enough to be copied in more than one piece when only part of
        // it is asked for, with bytes that differ from place to place.
        audio = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) })
        let file = directory.appendingPathComponent("01 Morning Static.flac")
        try audio.write(to: file)

        artwork = try DiskArtworkStore(root: directory.appendingPathComponent("artwork"))
        cover = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(repeating: 7, count: 64)
        coverID = try await artwork.store(cover)

        store = try SQLiteLibraryStore(url: directory.appendingPathComponent("library.sqlite"))
        try await store.upsert([
            Track(url: file, title: "Morning Static", artist: "Vera Lindqvist",
                  albumArtist: "Vera Lindqvist", albumTitle: "Sound of the Slow Hours",
                  genre: "Ambient", year: 2023, trackNumber: 1, discNumber: 1, duration: 201,
                  format: .cd, artworkID: coverID, dateAdded: Date(timeIntervalSince1970: 1_700_000_000)),
            Track(url: directory.appendingPathComponent("02 Slow Hours.flac"),
                  title: "Slow Hours", artist: "Vera Lindqvist", albumArtist: "Vera Lindqvist",
                  albumTitle: "Sound of the Slow Hours", year: 2023, trackNumber: 2,
                  discNumber: 1, duration: 202, format: .cd, artworkID: coverID,
                  dateAdded: Date(timeIntervalSince1970: 1_700_000_000)),
        ])
        let tracks = try await store.allTracks().sorted { $0.trackNumber ?? 0 < $1.trackNumber ?? 0 }
        let playlist = try await store.createPlaylist(named: "Evening")
        try await store.addTracks(tracks.map(\.id), to: playlist.id)
        try await store.setLiked(true, trackIDs: [tracks[0].id])
    }

    func client() -> RemoteLibraryClient {
        InProcessLibrary.client(library: store, artwork: artwork, name: "This iPhone",
                                serverVersion: "9.8.7", temporaryDirectory: directory)
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}

func withFixture(_ body: (LocalFixture) async throws -> Void) async throws {
    let fixture = try await LocalFixture()
    defer { fixture.remove() }
    try await body(fixture)
}

@Suite("A library on the device, read through the client")
struct InProcessLibraryTests {

    @Test("Connects and browses everything a screen asks for")
    func browsing() async throws {
        try await withFixture { fixture in
            let client = fixture.client()
            let info = try await client.connect()
            #expect(info.serverVersion == "9.8.7")
            #expect(info.protocolVersion == RemoteLibraryClient.protocolVersion)
            #expect(client.credentials.server.name == "This iPhone")

            let artist = try #require(try await client.artists().flatMap(\.artist).first)
            #expect(artist.name == "Vera Lindqvist")
            let albumID = try #require(try await client.artist(id: artist.id).album?.first?.id)
            let album = try await client.album(id: albumID)
            #expect(album.song?.map(\.title) == ["Morning Static", "Slow Hours"])
            let song = try #require(album.song?.first)
            #expect(try await client.song(id: song.id).title == "Morning Static")

            #expect(try await client.albums(.newest).map(\.name) == ["Sound of the Slow Hours"])
            #expect(try await client.search("slow hours").album.count == 1)
            #expect(try await client.genres().map(\.value) == ["Ambient"])
            #expect(try await client.playlists().map(\.name) == ["Evening"])
            let playlistID = try #require(try await client.playlists().first?.id)
            #expect(try await client.playlist(id: playlistID).entry?.count == 2)
            #expect(try await client.starred().song.map(\.title) == ["Morning Static"])
        }
    }

    @Test("A song downloads whole, and a cover arrives as its bytes")
    func files() async throws {
        try await withFixture { fixture in
            let client = fixture.client()
            let album = try #require(try await client.albums(.newest).first)
            let song = try #require(try await client.album(id: album.id).song?.first)

            let destination = fixture.directory.appendingPathComponent("kept/\(song.id).flac")
            try await client.download(songID: song.id, to: destination)
            // A Bool, not `==` on the data: a failure would print 3 MB.
            let arrived = try Data(contentsOf: destination) == fixture.audio
            #expect(arrived)

            let coverArt = try #require(album.coverArt)
            #expect(try await client.coverArt(id: coverArt) == fixture.cover)
        }
    }

    @Test("Unknown ids and missing files are the errors a Mac would give")
    func errors() async throws {
        try await withFixture { fixture in
            let client = fixture.client()
            do {
                _ = try await client.song(id: "tr-" + UUID().uuidString.lowercased())
                Issue.record("Expected .notFound")
            } catch let error as RemoteError {
                #expect(error == .notFound)
            }

            // The second song has no file on disk.
            let album = try #require(try await client.albums(.newest).first)
            let missing = try #require(try await client.album(id: album.id).song?.last)
            let destination = fixture.directory.appendingPathComponent("kept/missing.flac")
            await #expect(throws: RemoteError.self) {
                try await client.download(songID: missing.id, to: destination)
            }
            #expect(!FileManager.default.fileExists(atPath: destination.path))
        }
    }

    @Test("A change to the store moves the library revision")
    func revision() async throws {
        try await withFixture { fixture in
            let client = fixture.client()
            let before = try await client.libraryRevision()
            _ = try await fixture.store.createPlaylist(named: "Later")
            let after = try await client.libraryRevision()
            #expect(before != nil)
            #expect(before != after)
        }
    }

    @Test("A cancelled request throws CancellationError")
    func cancellation() async throws {
        try await withFixture { fixture in
            let client = fixture.client()
            let task = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return try await client.artists()
            }
            await #expect(throws: CancellationError.self) { try await task.value }
        }
    }

    @Test("Request query values survive the trip unchanged")
    func queryEncoding() throws {
        var components = URLComponents(string: "https://localhost:1/rest/search3")!
        components.queryItems = [.init(name: "query", value: "AC/DC + Ünïcode & more"),
                                 .init(name: "apiKey", value: "a+b")]
        components.percentEncodedQuery = components.percentEncodedQuery?
            .replacingOccurrences(of: "+", with: "%2B")
        var request = URLRequest(url: components.url!)
        request.setValue("bytes=0-9", forHTTPHeaderField: "Range")
        let converted = try #require(InProcessTransport.httpRequest(request))
        #expect(converted.method == .get)
        #expect(converted.path == "/rest/search3")
        #expect(converted.parameter("query") == "AC/DC + Ünïcode & more")
        #expect(converted.parameter("apiKey") == "a+b")
        #expect(converted.headers["range"] == "bytes=0-9")
        #expect(converted.remoteAddress == nil)
    }

    @Test("Part of a file is copied in pieces, exactly, and its length reported")
    func partialFile() throws {
        let fixture = FileManager.default.temporaryDirectory
            .appendingPathComponent("cadence-local-part-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fixture) }
        let bytes = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ $0 >> 9) })
        let source = fixture.appendingPathComponent("source")
        try bytes.write(to: source)
        let part = FileBody(url: source, offset: 1_234_567, length: 1_500_000)
        let destination = fixture.appendingPathComponent("part")
        try InProcessTransport.copy(part, to: destination)
        let copied = try Data(contentsOf: destination) == bytes.subdata(in: 1_234_567..<2_734_567)
        #expect(copied)

        let response = HTTPResponse(status: .partialContent, contentType: "audio/flac", file: part)
        let http = try InProcessTransport.urlResponse(response, url: source)
        #expect(http.statusCode == 206)
        #expect(http.value(forHTTPHeaderField: "Content-Length") == "1500000")
        #expect(http.value(forHTTPHeaderField: "Content-Type") == "audio/flac")
    }
}

#if os(macOS)
/// The same store served over TLS, as a Mac serves it, and in process.
/// Every browse answer must match: the in-process path is only worth having
/// if the screens cannot tell the difference.
@Suite("In process and over TLS give the same answers", .serialized)
struct InProcessMatchesTLSTests {

    @Test("Browse answers are identical")
    func sameAnswers() async throws {
        try await withFixture { fixture in
            let id = UUID().uuidString
            let identityStore = ServerIdentityStore(
                certificateURL: fixture.directory.appendingPathComponent("server-certificate.der"),
                keyTag: "com.formgeist.cadence.tests.\(id)")
            defer { identityStore.reset() }
            let identity = try identityStore.loadOrCreate(commonName: "Cadence Test")
            let key = UUID().uuidString
            let server = LibraryServer(configuration: .init(serverVersion: "9.8.7"),
                                       authenticator: FixedKeyAuthenticator(key: key),
                                       library: fixture.store, artwork: fixture.artwork)
            let listener = try HTTPListener.tls(identity: identity, loopbackOnly: true) {
                await server.respond(to: $0)
            }
            let port = try await listener.start()
            defer { listener.stop() }
            let tls = RemoteLibraryClient(credentials: RemoteCredentials(
                server: RemoteServer(host: "127.0.0.1", port: port,
                                     fingerprint: identity.fingerprint, name: "Test Mac"),
                apiKey: key, deviceID: UUID().uuidString))
            let local = fixture.client()

            #expect(try await local.artists() == tls.artists())
            let artistID = try #require(try await tls.artists().flatMap(\.artist).first?.id)
            #expect(try await local.artist(id: artistID) == tls.artist(id: artistID))
            let albumID = try #require(try await tls.albums(.newest).first?.id)
            #expect(try await local.album(id: albumID) == tls.album(id: albumID))
            #expect(try await local.albums(.newest) == tls.albums(.newest))
            #expect(try await local.albums(.alphabeticalByName) == tls.albums(.alphabeticalByName))
            #expect(try await local.search("slow") == tls.search("slow"))
            #expect(try await local.playlistList() == tls.playlistList())
            #expect(try await local.starred() == tls.starred())
            #expect(try await local.genres() == tls.genres())
            #expect(try await local.catalogs() == tls.catalogs())
            #expect(try await local.libraryRevision() == tls.libraryRevision())
            let coverID = try #require(try await tls.albums(.newest).first?.coverArt)
            #expect(try await local.coverArt(id: coverID) == tls.coverArt(id: coverID))
        }
    }
}
#endif
