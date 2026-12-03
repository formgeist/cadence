import Testing
import Foundation
@testable import CadenceLocal

@Suite("Editing playlists and likes in a library on the device", .serialized)
struct LocalLibraryEditingTests {

    @Test("A playlist made, filled, reordered and renamed reads back through the client")
    func playlistRoundTrip() async throws {
        try await withFolders { folders in
            let library = try await folders.open()
            _ = try await library.scan()
            let songs = try await library.client.search("").song.map(\.id)
            #expect(songs.count >= 3)
            let before = try await library.client.libraryRevision()

            let id = try await library.createPlaylist(named: "Road")
            #expect(id.hasPrefix("pl-"))
            try await library.addSongs([songs[0], songs[1], songs[2], songs[0]], toPlaylist: id)
            try await library.moveSongs(fromOffsets: [2], toOffset: 0, inPlaylist: id)
            try await library.removeSongs(atOffsets: [3], fromPlaylist: id)
            try await library.renamePlaylist(id, to: "Long Road")

            let playlist = try await library.client.playlist(id: id)
            #expect(playlist.name == "Long Road")
            #expect(playlist.entry?.map(\.id) == [songs[2], songs[0], songs[1]])
            #expect(try await library.client.libraryRevision() != before)

            try await library.deletePlaylist(id)
            #expect(try await library.client.playlists().isEmpty)
        }
    }

    @Test("Liking and unliking shows in Favorites and in the liked ids")
    func likes() async throws {
        try await withFolders { folders in
            let library = try await folders.open()
            _ = try await library.scan()
            let songs = try await library.client.search("").song.map(\.id)

            try await library.setLiked(true, songs: [songs[0], songs[1]])
            #expect(try await library.likedSongIDs() == [songs[0], songs[1]])
            #expect(Set(try await library.client.starred().song.map(\.id)) == [songs[0], songs[1]])

            try await library.setLiked(false, songs: [songs[0]])
            #expect(try await library.likedSongIDs() == [songs[1]])
        }
    }

    @Test("An id that is not this library's is refused, not looked up")
    func unknownIDs() async throws {
        try await withFolders { folders in
            let library = try await folders.open()
            await #expect(throws: LocalLibrary.EditError.unknownID("al-123")) {
                try await library.addSongs(["al-123"], toPlaylist: try await library.createPlaylist(named: "X"))
            }
            await #expect(throws: LocalLibrary.EditError.unknownID("tr-123")) {
                try await library.renamePlaylist("tr-123", to: "Y")
            }
        }
    }
}
