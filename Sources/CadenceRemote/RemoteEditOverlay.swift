import Foundation
import CadenceCore

/// The library as this device shows it: what the Mac last sent, with the
/// edits still waiting for it laid on top.
///
/// Edits that come out the same however often they are applied (renames,
/// deletes, likes, creating something not there yet) are always laid on.
/// Adding, removing and moving songs are not: those are laid on only while
/// the playlist is still at the version the edit was made against. Once the
/// Mac has applied one, the playlist's version has moved, and laying it on
/// again would add the songs twice.
enum RemoteEditOverlay {

    typealias Pending = RemoteEditQueue.Pending

    // MARK: Playlists

    /// - Parameters:
    ///   - versions: Each playlist's version as the Mac sent it.
    ///   - duration: A track's length, for the playlist's total.
    /// - Returns: The playlists, and their versions with a playlist made
    ///   here and not yet confirmed at `RemoteEditQueue.unknownVersion`.
    static func playlists(
        _ playlists: [Playlist], versions: [Playlist.ID: Int64], pending: [Pending],
        duration: (Track.ID) -> TimeInterval
    ) -> ([Playlist], [Playlist.ID: Int64]) {
        var list = playlists
        var versions = versions
        func index(_ wire: String) -> Int? {
            guard let id = RemoteIDs.uuid(wire, prefix: "pl-") else { return nil }
            return list.firstIndex { $0.id == id }
        }
        /// Whether a positional edit still applies: its playlist is at the
        /// version it was made against.
        func current(_ index: Int, _ pending: Pending) -> Bool {
            versions[list[index].id] == pending.seen
        }
        func recount(_ index: Int) {
            list[index].duration = list[index].trackIDs.reduce(0) { $0 + duration($1) }
        }
        for item in pending {
            switch item.edit.kind {
            case .createPlaylist(let wire, let name, let folder):
                guard let id = RemoteIDs.uuid(wire, prefix: "pl-"), index(wire) == nil else { continue }
                list.append(Playlist(id: id, name: name, trackIDs: [], duration: 0,
                                     folderID: folder.flatMap { RemoteIDs.uuid($0, prefix: "pf-") }))
                versions[id] = RemoteEditQueue.unknownVersion
            case .renamePlaylist(let wire, let name, _):
                if let i = index(wire) { list[i].name = name }
            case .deletePlaylist(let wire, _):
                if let i = index(wire) { list.remove(at: i) }
            case .movePlaylist(let wire, let folder):
                if let i = index(wire) { list[i].folderID = folder.flatMap { RemoteIDs.uuid($0, prefix: "pf-") } }
            case .addSongs(let wire, let songs):
                guard let i = index(wire), current(i, item) else { continue }
                list[i].trackIDs += songs.compactMap { RemoteIDs.uuid($0, prefix: "tr-") }
                recount(i)
            case .removeSongs(let wire, let positions, _):
                guard let i = index(wire), current(i, item) else { continue }
                let offsets = IndexSet(positions.filter(list[i].trackIDs.indices.contains))
                list[i].trackIDs = list[i].trackIDs.enumerated()
                    .filter { !offsets.contains($0.offset) }.map(\.element)
                recount(i)
            case .moveSongs(let wire, let positions, let to, _):
                guard let i = index(wire), current(i, item), to <= list[i].trackIDs.count else { continue }
                Ordering.move(&list[i].trackIDs,
                              fromOffsets: IndexSet(positions.filter(list[i].trackIDs.indices.contains)),
                              toOffset: to)
            case .deleteFolder(let wire):
                // The Mac keeps a deleted folder's playlists, at the top level.
                guard let folder = RemoteIDs.uuid(wire, prefix: "pf-") else { continue }
                for i in list.indices where list[i].folderID == folder { list[i].folderID = nil }
            default:
                continue
            }
        }
        return (list, versions)
    }

    static func folders(_ folders: [PlaylistFolder], pending: [Pending]) -> [PlaylistFolder] {
        var list = folders
        for item in pending {
            switch item.edit.kind {
            case .createFolder(let wire, let name):
                guard let id = RemoteIDs.uuid(wire, prefix: "pf-"), !list.contains(where: { $0.id == id }) else {
                    continue
                }
                list.append(PlaylistFolder(id: id, name: name))
            case .renameFolder(let wire, let name):
                guard let id = RemoteIDs.uuid(wire, prefix: "pf-"),
                      let i = list.firstIndex(where: { $0.id == id }) else { continue }
                list[i].name = name
            case .deleteFolder(let wire):
                guard let id = RemoteIDs.uuid(wire, prefix: "pf-") else { continue }
                list.removeAll { $0.id == id }
            default:
                continue
            }
        }
        return list
    }

    // MARK: Likes

    /// Newly liked songs first, as the Mac lists its likes newest first.
    static func liked(_ liked: [Track.ID], pending: [Pending]) -> [Track.ID] {
        var list = liked
        for item in pending {
            guard case .setLiked(let songs, let isLiked) = item.edit.kind else { continue }
            let ids = songs.compactMap { RemoteIDs.uuid($0, prefix: "tr-") }
            let set = Set(ids)
            list.removeAll { set.contains($0) }
            if isLiked { list.insert(contentsOf: ids, at: 0) }
        }
        return list
    }

    // MARK: Catalogs

    /// A new or changed catalog shows its new name and rules at once; its
    /// albums are the Mac's to work out, so they stay as they were (none,
    /// for a new one) until the Mac has answered.
    static func catalogs(
        _ catalogs: [SharedCatalog], versions: [Catalog.ID: Int64], pending: [Pending], now: Date
    ) -> ([SharedCatalog], [Catalog.ID: Int64]) {
        var list = catalogs
        var versions = versions
        for item in pending {
            switch item.edit.kind {
            case .saveCatalog(let wire, let name, let rules, _):
                guard let id = RemoteIDs.uuid(wire, prefix: "ca-") else { continue }
                let definition = Catalog.Definition(remote: rules)
                if let i = list.firstIndex(where: { $0.catalog.id == id }) {
                    list[i].catalog.name = name
                    list[i].catalog.definition = definition
                    list[i].summary = definition.summary()
                } else {
                    list.append(SharedCatalog(
                        catalog: Catalog(id: id, name: name, definition: definition, createdAt: now, updatedAt: now),
                        summary: definition.summary(), albumKeys: []))
                    versions[id] = RemoteEditQueue.unknownVersion
                }
            case .deleteCatalog(let wire, _):
                guard let id = RemoteIDs.uuid(wire, prefix: "ca-") else { continue }
                list.removeAll { $0.catalog.id == id }
            default:
                continue
            }
        }
        return (list, versions)
    }

    // MARK: Memories

    /// - Parameter subject: What a new memory is about, from the album or
    ///   song id it names; nil when this device can't tell, and the memory
    ///   then waits for the Mac to show it.
    static func memories(
        _ memories: [Memory], versions: [Memory.ID: Int64], pending: [Pending], now: Date,
        subject: (_ album: String?, _ song: String?) -> Memory.Subject?
    ) -> ([Memory], [Memory.ID: Int64]) {
        var list = memories
        var versions = versions
        for item in pending {
            switch item.edit.kind {
            case .saveMemory(let wire, let text, let album, let song, _):
                guard let id = RemoteIDs.uuid(wire, prefix: "me-") else { continue }
                if let i = list.firstIndex(where: { $0.id == id }) {
                    list[i].text = text
                    list[i].updatedAt = now
                } else if let about = subject(album, song) {
                    list.append(Memory(id: id, subject: about, text: text, createdAt: now))
                    versions[id] = RemoteEditQueue.unknownVersion
                }
            case .deleteMemory(let wire, _):
                guard let id = RemoteIDs.uuid(wire, prefix: "me-") else { continue }
                list.removeAll { $0.id == id }
            default:
                continue
            }
        }
        return (list, versions)
    }
}
