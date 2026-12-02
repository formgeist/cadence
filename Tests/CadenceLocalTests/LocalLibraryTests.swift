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
