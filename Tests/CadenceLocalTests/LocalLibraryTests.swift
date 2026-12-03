import Testing
import Foundation
import CadenceCore
import CadenceLibrary
import CadenceRemote
@testable import CadenceLocal

/// A music folder holding every fixture, some in a subfolder, plus a file the
/// phone can't play and one that isn't music; and a data folder beside it.
final class MusicFolders: Sendable {
    let root: URL
    let music: URL
    let data: URL

    static let playable = ["tagged.mp3", "tagged-aac.m4a", "tagged-alac.m4a", "tagged.aiff",
                           "tagged.flac", "plain.wav"]

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cadence-local-library-\(UUID().uuidString)")
        music = root.appendingPathComponent("Documents", isDirectory: true)
        data = root.appendingPathComponent("Library/Local", isDirectory: true)
        let album = music.appendingPathComponent("Vera Lindqvist/Sound of the Slow Hours", isDirectory: true)
        try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
        for name in Self.playable {
            let source = try #require(Bundle.module.url(forResource: name, withExtension: nil,
                                                        subdirectory: "Fixtures"))
            let folder = name == "plain.wav" ? music : album
            try FileManager.default.copyItem(at: source, to: folder.appendingPathComponent(name))
        }
        try Data("not decoded here".utf8).write(to: album.appendingPathComponent("bonus.ogg"))
        try Data("notes".utf8).write(to: album.appendingPathComponent("notes.txt"))
    }

    func open(music: URL? = nil) async throws -> LocalLibrary {
        try await LocalLibrary(musicFolder: music ?? self.music, dataFolder: data,
                               name: "This iPhone", serverVersion: "9.8.7")
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}

func withFolders(_ body: (MusicFolders) async throws -> Void) async throws {
    let folders = try MusicFolders()
    defer { folders.remove() }
    try await body(folders)
}

@Suite("A library on the device, from folder to screen", .serialized)
struct LocalLibraryTests {

    @Test("Scans every playable file, counts the rest, and browses through the client")
    func scanAndBrowse() async throws {
        try await withFolders { folders in
            let library = try await folders.open()
            let result = try await library.scan()
            #expect(result.summary.imported == MusicFolders.playable.count)
            #expect(result.summary.failed == 0)
            #expect(result.unplayable == 1)

            let client = library.client
            #expect(try await client.connect().serverVersion == "9.8.7")
            let albums = try await client.albums(.alphabeticalByName)
            #expect(albums.map(\.name).sorted() == ["Sound of the Slow Hours", "Unknown Album"])
            let album = try #require(albums.first { $0.name == "Sound of the Slow Hours" })
            let songs = try #require(try await client.album(id: album.id).song)
            #expect(songs.count == 5)
            #expect(Set(songs.compactMap(\.suffix)) == ["mp3", "m4a", "aiff", "flac"])
            #expect(album.coverArt != nil)
            let cover = try await client.coverArt(id: try #require(album.coverArt))
            #expect(!cover.isEmpty)
        }
    }

    @Test("The player is handed the file in the music folder, not a copy")
    func playsInPlace() async throws {
        try await withFolders { folders in
            let library = try await folders.open()
            try await library.scan()
            let songs = try await library.client.search("").song
            for song in songs {
                let location = RemoteTrackLocation.url(songID: song.id, suffix: song.suffix)
                let file = try await library.tracks.fileURL(for: location)
                #expect(file.path.hasPrefix(library.musicFolder.path + "/"))
                #expect(FileManager.default.fileExists(atPath: file.path))
            }
            #expect(songs.count == MusicFolders.playable.count)
        }
    }

    @Test("A rescan skips unchanged files and drops deleted ones")
    func rescan() async throws {
        try await withFolders { folders in
            let library = try await folders.open()
            try await library.scan()
            let again = try await library.scan()
            #expect(again.summary.imported == 0)
            #expect(again.summary.skipped == MusicFolders.playable.count)

            try FileManager.default.removeItem(at: folders.music.appendingPathComponent("plain.wav"))
            let after = try await library.scan()
            #expect(after.summary.removed == 1)
            #expect(try await library.client.albums(.newest).map(\.name) == ["Sound of the Slow Hours"])
        }
    }

    @Test("A moved container keeps every track, its id, playlists and likes")
    func containerMoved() async throws {
        try await withFolders { folders in
            let before = try await folders.open()
            try await before.scan()
            let tracks = try await before.store.allTracks()
            let playlist = try await before.store.createPlaylist(named: "Evening")
            #expect(playlist.name == "Evening")
            try await before.store.addTracks(tracks.map(\.id), to: playlist.id)
            try await before.store.setLiked(true, trackIDs: [tracks[0].id])

            // What an app update can do: the same folders, at a new path.
            let moved = folders.root.appendingPathComponent("Documents-after-update", isDirectory: true)
            try FileManager.default.moveItem(at: folders.music, to: moved)

            let after = try await folders.open(music: moved)
            let relocated = try await after.store.allTracks()
            #expect(Set(relocated.map(\.id)) == Set(tracks.map(\.id)))
            #expect(relocated.allSatisfy { $0.url.path.hasPrefix(after.musicFolder.path + "/") })

            let scan = try await after.scan()
            #expect(scan.summary.removed == 0)
            #expect(scan.summary.imported == 0)
            let playlistID = try #require(try await after.client.playlists().first?.id)
            #expect(try await after.client.playlist(id: playlistID).entry?.count == tracks.count)
            #expect(try await after.store.likedTrackIDs() == [tracks[0].id])
        }
    }

    @Test("Opening at the same path again changes nothing")
    func reopen() async throws {
        try await withFolders { folders in
            let first = try await folders.open()
            try await first.scan()
            let ids = Set(try await first.store.allTracks().map(\.id))
            let second = try await folders.open()
            #expect(Set(try await second.store.allTracks().map(\.id)) == ids)
            #expect(try await second.scan().summary.imported == 0)
        }
    }

    @Test("A track whose file is gone, or that isn't in the library, fails to play clearly")
    func playbackErrors() async throws {
        try await withFolders { folders in
            let library = try await folders.open()
            try await library.scan()
            let song = try #require(try await library.client.search("plain").song.first)
            try FileManager.default.removeItem(at: folders.music.appendingPathComponent("plain.wav"))
            await #expect(throws: PlaybackError.self) {
                try await library.tracks.fileURL(for: RemoteTrackLocation.url(songID: song.id, suffix: "wav"))
            }
            let unknown = RemoteTrackLocation.url(songID: "tr-" + UUID().uuidString.lowercased(), suffix: nil)
            await #expect(throws: PlaybackError.self) {
                try await library.tracks.fileURL(for: unknown)
            }
        }
    }

    @Test("Song ids are read only in the form the server issues")
    func songIDs() {
        let id = UUID()
        #expect(LibraryTrackSource.trackID(fromSongID: "tr-" + id.uuidString.lowercased()) == id)
        #expect(LibraryTrackSource.trackID(fromSongID: "tr-" + id.uuidString.uppercased()) == nil)
        #expect(LibraryTrackSource.trackID(fromSongID: "pl-" + id.uuidString.lowercased()) == nil)
        #expect(LibraryTrackSource.trackID(fromSongID: "tr-nonsense") == nil)
    }
}

extension MusicFolders {
    /// A folder outside Documents, as the folder picker would hand over:
    /// in iCloud Drive, on a USB drive. Holds copies of two fixtures.
    func makeElsewhere(_ name: String = "Elsewhere") throws -> URL {
        let folder = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for file in ["tagged.mp3", "tagged.flac"] {
            let source = try #require(Bundle.module.url(forResource: file, withExtension: nil,
                                                        subdirectory: "Fixtures"))
            try FileManager.default.copyItem(at: source, to: folder.appendingPathComponent(file))
        }
        return folder
    }
}

@Suite("Linked folders and iCloud placeholders", .serialized)
struct LinkedFolderTests {

    @Test("A file moved between Documents and a linked folder keeps its id, playlist place and like")
    func moveAcrossFolders() async throws {
        try await withFolders { folders in
            let elsewhere = try folders.makeElsewhere()
            let library = try await folders.open()
            try await library.link(elsewhere)
            try await library.scan()

            let album = folders.music.appendingPathComponent("Vera Lindqvist/Sound of the Slow Hours")
            let original = try #require(try await library.store.allTracks()
                .first { $0.url.deletingLastPathComponent().lastPathComponent == album.lastPathComponent
                    && $0.url.lastPathComponent == "tagged.mp3" })
            let playlist = try await library.store.createPlaylist(named: "Evening")
            try await library.store.addTracks([original.id], to: playlist.id)
            try await library.store.setLiked(true, trackIDs: [original.id])

            // Out to the linked folder, which already has a copy of its own
            // at its top level, so the move goes into a folder there.
            let away = elsewhere.appendingPathComponent("Moved", isDirectory: true)
            try FileManager.default.createDirectory(at: away, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: album.appendingPathComponent("tagged.mp3"),
                                             to: away.appendingPathComponent("tagged.mp3"))
            var scan = try await library.scan()
            #expect(scan.summary.moved == 1)
            #expect(scan.summary.removed == 0)
            #expect(try await library.store.likedTrackIDs() == [original.id])
            let moved = try #require(try await library.store.allTracks().first { $0.id == original.id })
            #expect(moved.url.deletingLastPathComponent().lastPathComponent == "Moved")

            // And back into Documents, under a new name.
            try FileManager.default.moveItem(at: away.appendingPathComponent("tagged.mp3"),
                                             to: folders.music.appendingPathComponent("Back.mp3"))
            scan = try await library.scan()
            #expect(scan.summary.moved == 1)
            #expect(scan.summary.removed == 0)
            #expect(try await library.store.likedTrackIDs() == [original.id])
            let playlistID = try #require(try await library.client.playlists().first?.id)
            #expect(try await library.client.playlist(id: playlistID).entry?.count == 1)
        }
    }

    @Test("A linked folder is scanned with Documents, and unlinking takes its tracks out")
    func linkScanUnlink() async throws {
        try await withFolders { folders in
            let elsewhere = try folders.makeElsewhere()
            let library = try await folders.open()
            let linked = try await library.link(elsewhere)
            #expect(linked.isAvailable && linked.name == "Elsewhere")

            let result = try await library.scan()
            #expect(result.summary.imported == MusicFolders.playable.count + 2)
            #expect(result.unavailableFolders == 0)

            try await library.unlink(linked.id)
            #expect(await library.linkedFolders().isEmpty)
            #expect(try await library.store.allTracks().count == MusicFolders.playable.count)
            // The files themselves are not touched.
            #expect(FileManager.default.fileExists(atPath: elsewhere.appendingPathComponent("tagged.mp3").path))
            #expect(try await library.scan().summary.removed == 0)
        }
    }

    @Test("Folders that are, contain or sit inside a library folder are refused")
    func overlaps() async throws {
        try await withFolders { folders in
            let elsewhere = try folders.makeElsewhere()
            let library = try await folders.open()
            try await library.link(elsewhere)

            let inside = folders.music.appendingPathComponent("Vera Lindqvist", isDirectory: true)
            for folder in [folders.music, inside, elsewhere, folders.root] {
                await #expect(throws: LocalLibrary.LinkError.self) { try await library.link(folder) }
            }
            let missing = folders.root.appendingPathComponent("Nowhere", isDirectory: true)
            await #expect(throws: LocalLibrary.LinkError.unreadable) { try await library.link(missing) }
            #expect(await library.linkedFolders().count == 1)
        }
    }

    @Test("A linked folder is remembered, and followed when it moves")
    func remembersAndFollows() async throws {
        try await withFolders { folders in
            let elsewhere = try folders.makeElsewhere()
            let first = try await folders.open()
            try await first.link(elsewhere)
            try await first.scan()
            let ids = Set(try await first.store.allTracks().map(\.id))

            let renamed = folders.root.appendingPathComponent("Renamed", isDirectory: true)
            try FileManager.default.moveItem(at: elsewhere, to: renamed)

            let second = try await folders.open()
            let linked = try #require(await second.linkedFolders().first)
            #expect(linked.isAvailable)
            #expect(linked.url.lastPathComponent == "Renamed")
            #expect(Set(try await second.store.allTracks().map(\.id)) == ids)
            let scan = try await second.scan()
            #expect(scan.summary.imported == 0 && scan.summary.removed == 0)
        }
    }

    @Test("A folder that can't be reached keeps its tracks and is not scanned")
    func unavailable() async throws {
        try await withFolders { folders in
            let elsewhere = try folders.makeElsewhere()
            let first = try await folders.open()
            try await first.link(elsewhere)
            try await first.scan()
            let count = try await first.store.allTracks().count

            // As good as unplugged.
            try FileManager.default.removeItem(at: elsewhere)

            let second = try await folders.open()
            let linked = try #require(await second.linkedFolders().first)
            #expect(!linked.isAvailable)
            let scan = try await second.scan()
            #expect(scan.unavailableFolders == 1)
            #expect(scan.summary.removed == 0)
            #expect(try await second.store.allTracks().count == count)
        }
    }

    @Test("A file iCloud swapped for a placeholder stays; a new placeholder waits")
    func placeholders() async throws {
        try await withFolders { folders in
            let library = try await folders.open()
            try await library.scan()
            let song = try #require(try await library.client.search("plain").song.first)

            let wav = folders.music.appendingPathComponent("plain.wav")
            try FileManager.default.removeItem(at: wav)
            try Data().write(to: LocalLibrary.placeholder(for: wav))
            try Data().write(to: folders.music.appendingPathComponent(".New Song.mp3.icloud"))
            try Data().write(to: folders.music.appendingPathComponent(".notes.txt.icloud"))

            let scan = try await library.scan()
            #expect(scan.summary.removed == 0)
            #expect(scan.summary.imported == 0)
            #expect(scan.waitingForDownload == 2)
            #expect(try await library.store.allTracks().count == MusicFolders.playable.count)

            // Not really in iCloud here, so it can't arrive: a clear failure.
            await #expect(throws: PlaybackError.self) {
                try await library.tracks.fileURL(for: RemoteTrackLocation.url(songID: song.id, suffix: "wav"))
            }
        }
    }

    @Test("Placeholder names map to the files they stand for")
    func placeholderNames() {
        let folder = URL(fileURLWithPath: "/music/Album", isDirectory: true)
        #expect(LocalLibrary.realFile(forPlaceholder: folder.appendingPathComponent(".01 Song.flac.icloud"))
                == folder.appendingPathComponent("01 Song.flac"))
        #expect(LocalLibrary.realFile(forPlaceholder: folder.appendingPathComponent("01 Song.flac")) == nil)
        #expect(LocalLibrary.realFile(forPlaceholder: folder.appendingPathComponent(".icloud")) == nil)
        #expect(LocalLibrary.realFile(forPlaceholder: folder.appendingPathComponent("..icloud")) == nil)
        #expect(LocalLibrary.placeholder(for: folder.appendingPathComponent("01 Song.flac"))
                == folder.appendingPathComponent(".01 Song.flac.icloud"))
    }
}
