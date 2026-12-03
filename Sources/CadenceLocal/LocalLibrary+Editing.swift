import Foundation
import CadenceCore
import CadenceLibrary
import CadenceServer

/// Playlists and likes, for the library on this device.
///
/// A Mac's library is read-only to the devices it shares with, and the
/// sharing protocol has no way to write. The library on a phone is its own,
/// so its app edits the store directly, through these. They take and return
/// the ids the screens hold, the ones on the wire (`tr-…`, `pl-…`); an id
/// that isn't one throws `EditError.unknownID`. Each write moves the
/// library's revision, as an edit on the Mac does; the app clears its cache
/// and reloads its screens after one.
extension LocalLibrary {

    public enum EditError: Error, Equatable {
        /// Not a song or playlist id this library issued.
        case unknownID(String)
    }

    /// Makes an empty playlist, outside any folder, and returns its id.
    public func createPlaylist(named name: String) async throws -> String {
        WireID.playlist(try await store.createPlaylist(named: name).id)
    }

    public func renamePlaylist(_ id: String, to name: String) async throws {
        try await store.renamePlaylist(try playlistID(id), to: name)
    }

    public func deletePlaylist(_ id: String) async throws {
        try await store.deletePlaylist(try playlistID(id))
    }

    /// Adds songs at the end, in the order given. A song may be in a
    /// playlist more than once.
    public func addSongs(_ ids: [String], toPlaylist playlist: String) async throws {
        try await store.addTracks(try ids.map(trackID), to: try playlistID(playlist))
    }

    /// Removes the songs at these positions; a playlist can hold a song
    /// twice, so positions say which one.
    public func removeSongs(atOffsets offsets: IndexSet, fromPlaylist playlist: String) async throws {
        try await store.removeTracks(atOffsets: offsets, from: try playlistID(playlist))
    }

    /// Moves songs, as `Array.move(fromOffsets:toOffset:)` does.
    public func moveSongs(fromOffsets source: IndexSet, toOffset destination: Int,
                          inPlaylist playlist: String) async throws {
        try await store.moveTracks(fromOffsets: source, toOffset: destination, in: try playlistID(playlist))
    }

    public func setLiked(_ liked: Bool, songs ids: [String]) async throws {
        try await store.setLiked(liked, trackIDs: try ids.map(trackID))
    }

    /// The ids of every liked song, for drawing hearts.
    public func likedSongIDs() async throws -> Set<String> {
        Set(try await store.likedTrackIDs().map(WireID.song))
    }

    private func playlistID(_ wire: String) throws -> Playlist.ID {
        guard let id = WireID.playlist(from: wire) else { throw EditError.unknownID(wire) }
        return id
    }

    private func trackID(_ wire: String) throws -> Track.ID {
        guard let id = WireID.track(from: wire) else { throw EditError.unknownID(wire) }
        return id
    }
}
