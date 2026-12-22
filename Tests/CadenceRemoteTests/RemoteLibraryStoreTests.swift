import Testing
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import CadenceCore
import CadenceLibrary
@testable import CadenceServer
@testable import CadenceRemote

@Suite("Another Mac's library as a LibraryStore", .serialized)
struct RemoteLibraryStoreTests {

    /// Adds a compilation to the server's library: two tracks whose
    /// performers differ from the album artist.
    private func addCompilation(to server: LiveServer) async throws {
        try await server.store.upsert([
            Track(url: server.directory.appendingPathComponent("c1.flac"),
                  title: "Opening", artist: "Ada Moss", albumArtist: "Various Artists",
                  albumTitle: "Night Tapes", year: 2021, trackNumber: 1, discNumber: 1,
                  duration: 180, format: .cd),
            Track(url: server.directory.appendingPathComponent("c2.mp3"),
                  title: "Closing", artist: "Ben Hale", albumArtist: "Various Artists",
                  albumTitle: "Night Tapes", year: 2021, trackNumber: 2, discNumber: 1,
                  duration: 190, format: AudioFormat(codec: .mp3, sampleRate: 44_100,
                                                     bitDepth: nil, channelCount: 2,
                                                     bitRate: 320)),
        ])
    }

    @Test("Every track arrives, across pages, with the Mac's ids and album artists")
    func listing() async throws {
        try await withServer { server in
            try await addCompilation(to: server)
            // Pages of one, so four tracks take five requests.
            let store = RemoteLibraryStore(client: try await server.pair(), pageSize: 1)

            let tracks = try await store.allTracks()
            let macTracks = try await server.store.allTracks()
            #expect(Set(tracks.map(\.id)) == Set(macTracks.map(\.id)))

            // A compilation track names the album artist, not its performer,
            // so the album holds together.
            let opening = try #require(tracks.first { $0.title == "Opening" })
            #expect(opening.artist == "Ada Moss")
            #expect(opening.albumArtist == "Various Artists")

            let albums = try await store.albums()
            #expect(Set(albums.map(\.key)) == Set(Album.grouped(from: macTracks).map(\.key)))
            let tapes = try #require(albums.first { $0.title == "Night Tapes" })
            #expect(tapes.tracks.map(\.title) == ["Opening", "Closing"])
            #expect(try await store.album(for: tapes.key)?.tracks.count == 2)
            #expect(try await store.albums(byArtist: "Various Artists").map(\.title) == ["Night Tapes"])
        }
    }

    @Test("A device paired through a paired one reads the same library")
    func pairedThroughAnotherDevice() async throws {
        try await withServer { server in
            try await addCompilation(to: server)
            let claim = DeviceClaim.make(name: "Living Room")
            try await server.pair().authorize(claim)
            let credentials = try await RemoteDeviceClaim.pair(
                claim, host: "127.0.0.1", port: server.port, serverName: "Test Mac")

            let tv = RemoteLibraryStore(client: RemoteLibraryClient(credentials: credentials))
            let macTracks = try await server.store.allTracks()
            #expect(Set(try await tv.allTracks().map(\.id)) == Set(macTracks.map(\.id)))
            // It is its own device: revoking the phone leaves it paired.
            let phone = try #require(await server.devices.all().first { $0.name == "Test Phone" })
            try await server.devices.revoke(phone.id)
            #expect(try await tv.allTracks().count == macTracks.count)
        }
    }

    @Test("A track's ReplayGain comes across, and an untagged one stays untagged")
    func replayGain() async throws {
        try await withServer { server in
            let gain = ReplayGain(trackGain: -7.5, trackPeak: 0.98, albumGain: -8.25, albumPeak: 1.0)
            try await server.store.upsert([
                Track(url: server.directory.appendingPathComponent("loud.flac"),
                      title: "Loud", artist: "Ada Moss", albumTitle: "Hot Master",
                      duration: 180, replayGain: gain),
            ])
            let tracks = try await RemoteLibraryStore(client: try await server.pair()).allTracks()
            #expect(try #require(tracks.first { $0.title == "Loud" }).replayGain == gain)
            #expect(tracks.filter { $0.title != "Loud" }.allSatisfy { $0.replayGain == nil })
        }
    }

    @Test("Lyrics come across: timed ones with their times, plain ones without, none for a bare song")
    func lyrics() async throws {
        try await withServer { server in
            try await addCompilation(to: server)
            let mac = try await server.store.allTracks()
            #expect(mac.count >= 3)
            try await server.store.replaceLyrics(
                under: server.directory,
                with: [.init(trackURL: mac[0].url, kind: "lrc",
                             text: "[00:01.50]First\n[01:02.25]Second", fingerprint: "a"),
                       .init(trackURL: mac[1].url, kind: "txt",
                             text: "Only words\n\nSecond verse", fingerprint: "b")])

            let store = RemoteLibraryStore(client: try await server.pair())
            let timed = try #require(try await store.lyrics(for: mac[0].id))
            #expect(timed.isSynced)
            #expect(timed.lines == [.init(start: 1.5, text: "First"), .init(start: 62.25, text: "Second")])

            let plain = try #require(try await store.lyrics(for: mac[1].id))
            #expect(!plain.isSynced)
            #expect(plain.lines.map(\.text) == ["Only words", "", "Second verse"])

            #expect(try await store.lyrics(for: mac[2].id) == nil)
            #expect(try await store.lyrics(for: UUID()) == nil)
        }
    }

    @Test("Artists are worked out as the Mac's own store works them out")
    func artists() async throws {
        try await withServer { server in
            try await addCompilation(to: server)
            let store = RemoteLibraryStore(client: try await server.pair())
            #expect(try await store.artists() == (try await server.store.artists()))
        }
    }

    @Test("Playlists come with their tracks, and likes in the Mac's order")
    func playlistsAndLikes() async throws {
        try await withServer { server in
            let mac = try await server.store.allTracks()
            let playlist = try await server.store.createPlaylist(named: "Evening")
            try await server.store.addTracks([mac[1].id, mac[0].id, mac[1].id], to: playlist.id)
            try await server.store.setLiked(true, trackIDs: [mac[0].id])
            try await server.store.setLiked(true, trackIDs: [mac[1].id])

            let store = RemoteLibraryStore(client: try await server.pair())
            let playlists = try await store.playlists()
            #expect(playlists.map(\.id) == [playlist.id])
            #expect(playlists.first?.trackIDs == [mac[1].id, mac[0].id, mac[1].id])
            #expect(try await store.likedTrackIDs() == (try await server.store.likedTrackIDs()))
        }
    }

    @Test("Catalogs come with the albums the Mac picked out, even by rules the listing can't test")
    func sharedCatalogs() async throws {
        try await withServer { server in
            // A label and a playlist: neither is in what the listing carries.
            try await server.store.upsert([
                Track(url: server.directory.appendingPathComponent("e1.flac"),
                      title: "Kulla", artist: "Jan Garbarek", albumTitle: "Dis",
                      year: 1977, label: "ECM", trackNumber: 1, discNumber: 1,
                      duration: 400, format: .cd),
            ])
            let mac = try await server.store.allTracks()
            let dis = try #require(mac.first { $0.title == "Kulla" })
            let other = try #require(mac.first { $0.albumKey != dis.albumKey })
            let evening = try await server.store.createPlaylist(named: "Evening")
            try await server.store.addTracks([other.id], to: evening.id)
            let ecm = Catalog(name: "ECM", definition: .init(rules: [CatalogRule(field: .label, text: "ECM")]))
            let fromPlaylist = Catalog(name: "Evening's", definition: .init(
                rules: [CatalogRule(field: .playlist, op: .is, text: evening.id.uuidString)]))
            try await server.store.saveCatalog(ecm)
            try await server.store.saveCatalog(fromPlaylist)

            let store = RemoteLibraryStore(client: try await server.pair())
            let shared = try #require(try await store.sharedCatalogs())
            #expect(Set(shared.map(\.catalog.id)) == [ecm.id, fromPlaylist.id])
            let ecmShared = try #require(shared.first { $0.catalog.id == ecm.id })
            #expect(ecmShared.catalog.name == "ECM")
            #expect(ecmShared.summary == "Label is ECM")
            #expect(ecmShared.albumKeys == [dis.albumKey])
            // The keys are the listing's own albums.
            let albums = try await store.albums()
            #expect(albums.contains { $0.key == dis.albumKey })
            #expect(shared.first { $0.catalog.id == fromPlaylist.id }?.albumKeys == [other.albumKey])
            // The rules stay on the Mac.
            #expect(try await store.catalogs().isEmpty)
        }
    }

    @Test("Folders come in the Mac's order, with their playlists filed in them")
    func folders() async throws {
        try await withServer { server in
            let moods = try await server.store.createPlaylistFolder(named: "Moods")
            let empty = try await server.store.createPlaylistFolder(named: "Empty")
            let calm = try await server.store.createPlaylist(named: "Calm")
            let loose = try await server.store.createPlaylist(named: "Loose")
            try await server.store.movePlaylist(calm.id, toFolder: moods.id)

            let client = try await server.pair()
            let store = RemoteLibraryStore(client: client)
            #expect(try await store.playlistFolders() == [moods, empty])
            let filed = Dictionary(uniqueKeysWithValues: try await store.playlists().map { ($0.id, $0.folderID) })
            #expect(filed[calm.id] == .some(moods.id))
            #expect(filed[loose.id] == .some(nil))

            let list = try await client.playlistList()
            #expect(list.folders.map(\.name) == ["Moods", "Empty"])
            #expect(list.playlists(in: list.folders[0].id).map(\.name) == ["Calm"])
            #expect(list.playlists(in: list.folders[1].id).isEmpty)
            #expect(list.unfiled.map(\.name) == ["Loose"])
        }
    }

    @Test("Search answers with the listing's tracks")
    func search() async throws {
        try await withServer { server in
            try await addCompilation(to: server)
            let store = RemoteLibraryStore(client: try await server.pair())
            let tracks = try await store.allTracks()
            let hits = try await store.tracks(matching: "Opening")
            #expect(hits.map(\.title) == ["Opening"])
            #expect(hits.first == tracks.first { $0.title == "Opening" })
            #expect(try await store.tracks(matching: "  ").isEmpty)
        }
    }

    @Test("With the Mac gone, the library it last sent is still there")
    func offline() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cadence-remote-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try await withServer { server in
            let client = try await server.pair(cache: RemoteMetadataCache(directory: directory))
            let mac = try await server.store.allTracks()
            try await server.store.setLiked(true, trackIDs: [mac[0].id])

            let online = RemoteLibraryStore(client: client)
            let tracks = try await online.allTracks()
            let playlists = try await online.playlists()
            let likes = try await online.likedTrackIDs()

            server.listener.stop()

            // A fresh store, as after a relaunch.
            let offline = RemoteLibraryStore(client: client)
            #expect(try await offline.allTracks() == tracks)
            #expect(try await offline.playlists() == playlists)
            #expect(try await offline.likedTrackIDs() == likes)
        }
    }

    @Test("Nothing cached and no Mac is the network's error, not the cache's")
    func offlineWithoutCache() async throws {
        try await withServer { server in
            let store = RemoteLibraryStore(client: try await server.pair())
            server.listener.stop()
            await expectError(.unreachable) { _ = try await store.allTracks() }
        }
    }

    @Test("Every change is refused without asking the Mac")
    func readOnly() async throws {
        try await withServer { server in
            let store = RemoteLibraryStore(client: try await server.pair())
            let id = try #require(try await server.store.allTracks().first?.id)
            await expectError(.readOnly) { _ = try await store.createPlaylist(named: "New") }
            await expectError(.readOnly) { try await store.setLiked(true, trackIDs: [id]) }
            await expectError(.readOnly) { try await store.remove(trackIDs: [id]) }
            await expectError(.readOnly) { try await store.upsert([]) }
            #expect(try await server.store.likedTrackIDs().isEmpty)
            #expect(try await server.store.playlists().isEmpty)
        }
    }

    @Test("An album's history comes across, and an album without one has none")
    func albumHistory() async throws {
        try await withServer { server in
            try await addCompilation(to: server)
            let tapes = Album.Key(albumArtist: "Various Artists", title: "Night Tapes", year: 2021)
            let text = "---\nalbum: Night Tapes\n---\n\n## Overview\n\nTwo friends, one tape."
            let changed = Date(timeIntervalSince1970: 1_700_000_000)
            try await server.store.replaceAlbumHistories(under: server.directory, with: [
                .init(path: server.directory.appendingPathComponent("history.md"), album: tapes,
                      history: AlbumHistory(text: text, updatedAt: changed), fingerprint: "1-1"),
            ])
            let client = try await server.pair()
            let other = try #require(try await server.store.albums().first { $0.key != tapes })

            #expect(try await client.album(id: tapes.stableID).cadenceHasHistory == true)
            #expect(try await client.album(id: other.key.stableID).cadenceHasHistory == nil)
            #expect(try await client.albumHistory(id: tapes.stableID)?.text == text)
            #expect(try await client.albumHistory(id: other.key.stableID) == nil)
            #expect(try await client.albumHistory(id: "al-not-an-album") == nil)

            let store = RemoteLibraryStore(client: client)
            #expect(try await store.albumHistory(for: tapes)
                    == AlbumHistory(text: text, updatedAt: changed))
            #expect(try await store.albumHistory(for: other.key) == nil)
        }
    }
}

@Suite("Another Mac's covers as an ArtworkStore", .serialized)
struct RemoteArtworkStoreTests {

    @Test("A cover is fetched once, kept, and still there without the Mac")
    func cover() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cadence-remote-art-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try await withServer { server in
            // A PNG signature is all the server checks before sending a cover.
            let bytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
                + Data((0..<2_000).map { UInt8(truncatingIfNeeded: $0 &* 7) })
            let id = try await server.artwork.store(bytes)
            let covers = RemoteArtworkStore(client: try await server.pair(), directory: directory)

            let fetched = try await covers.full(for: id)
            #expect(fetched == bytes)

            server.listener.stop()
            #expect(try await covers.full(for: id) == bytes)
            // Neither cached nor reachable: an error, so the app asks again
            // later rather than remembering the cover as missing.
            await expectError(.unreachable) {
                _ = try await covers.full(for: String(repeating: "a", count: 64))
            }

            // The id is not a file name.
            let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            #expect(names.count == 1)
            #expect(!names.contains { $0.contains(id) })

            await expectError(.readOnly) { _ = try await covers.store(bytes) }
        }
    }

    @Test("A cover the Mac does not have is a placeholder")
    func missing() async throws {
        try await withServer { server in
            let covers = RemoteArtworkStore(
                client: try await server.pair(),
                directory: server.directory.appendingPathComponent("client-art"))
            #expect(try await covers.full(for: String(repeating: "b", count: 64)) == nil)
        }
    }

    @Test("A grid's worth of covers asked for at once all arrive")
    func burst() async throws {
        try await withServer { server in
            var ids: [String] = []
            for seed in 0..<200 { ids.append(try await server.artwork.store(Self.jpeg(seed))) }
            // A short timeout stands in for a slow network: sent all at once,
            // most of these used to wait out their timeout in the queue.
            let paired = try await server.pair()
            let client = RemoteLibraryClient(credentials: paired.credentials, timeout: 3)
            let covers = RemoteArtworkStore(
                client: client, directory: server.directory.appendingPathComponent("client-art"))

            let arrived = await withTaskGroup(of: Bool.self) { group in
                for id in ids {
                    group.addTask { (try? await covers.thumbnail(for: id, maxPixelSize: 400)) != nil }
                }
                return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
            }
            #expect(arrived == ids.count)
        }
    }

    /// A distinct, real JPEG per seed, large enough that cutting a thumbnail
    /// takes the server a moment.
    private static func jpeg(_ seed: Int) -> Data {
        let side = 1_400
        let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        for band in 0..<40 {
            context.setFillColor(red: CGFloat((seed * 13 + band * 7) % 255) / 255,
                                 green: CGFloat((seed * 3 + band) % 255) / 255,
                                 blue: CGFloat(band * 6 % 255) / 255, alpha: 1)
            context.fill(CGRect(x: band * 30, y: (band * seed) % 900, width: 400, height: 500))
        }
        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(
            output, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return output as Data
    }
}

@Suite("Remote store listing fetch", .serialized)
struct RemoteListingSharingTests {

    @Test("Tracks and artists asked for at once both answer")
    func sharedListing() async throws {
        try await withServer { server in
            // Pages of one, so the listing spans several requests while the
            // second caller waits on it.
            let store = RemoteLibraryStore(client: try await server.pair(), pageSize: 1)
            async let tracks = store.allTracks()
            async let artists = store.artists()
            let (listed, named) = try await (tracks, artists)
            #expect(listed.count == 2)
            #expect(named.map(\.name) == ["Vera Lindqvist"])
        }
    }

}

