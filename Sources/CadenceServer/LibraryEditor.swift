import Foundation
import CadenceCore
import CadenceLibrary

/// What a paired device is told about one edit it sent.
struct EditAnswer: Codable, Sendable, Equatable {
    enum Status: String, Codable, Sendable {
        /// Made. `version` is the changed item's new version, where it has one.
        case applied
        /// The item changed after the device last read it. `version` is its
        /// version now. The device reloads and shows the newer state.
        case stale
        /// The item is not in the library: deleted, or never there.
        case notFound
        /// The edit is malformed or breaks a rule. `message` says which.
        case invalid
    }

    /// The edit's id, as the device sent it.
    var id: String
    var status: Status
    var message: String?
    var version: Int64?
}

/// `applyCadenceEdits`' answer: one entry per edit, in the order sent.
struct EditAnswers: Encodable, Sendable {
    var edit: [EditAnswer]
}

/// Applies the edits paired devices send: playlists and their folders,
/// likes, memories and catalogs.
///
/// **Who.** Only a device the user has allowed to edit, which
/// `LibraryServer` checks before anything here runs.
///
/// **One batch at a time.** An actor, so the check that an edit is not stale
/// and the write it allows cannot interleave with another device's batch.
///
/// **Each edit once.** A device names each edit with an id of its own, and
/// the answer is kept under that id. An edit sent again, because the device
/// never heard the answer, gets the same answer and changes nothing.
///
/// **Stale edits are refused, not merged.** Edits that depend on what the
/// device last saw (removing or moving songs by position, renaming,
/// deleting, changing a memory or a catalog) carry that item's version as
/// `base`. If the item has changed since, the edit is refused as `stale`.
/// Edits that cannot go wrong that way (liking, adding songs, creating)
/// carry no version.
///
/// Rules on names, memory text, catalog rules and limits are the ones the
/// agent write tools use, shared with `LibraryWriteTools`.
actor LibraryEditor {

    /// Edits in one request. A device with more pending sends them in turns.
    static let maximumEdits = 100

    private let library: SQLiteLibraryStore
    private let now: @Sendable () -> Date
    private let onChange: (@Sendable (LibraryChange, PairedDevice.ID) async -> Void)?

    init(library: SQLiteLibraryStore, now: @escaping @Sendable () -> Date,
         onChange: (@Sendable (LibraryChange, PairedDevice.ID) async -> Void)?) {
        self.library = library
        self.now = now
        self.onChange = onChange
    }

    /// Applies a batch in order. A refused edit does not stop the ones after
    /// it. Throws `EndpointFailure` for a body that is not a batch at all,
    /// and the store's error when the library cannot be written, in which
    /// case the edits answered so far are kept and the rest are not tried.
    func apply(_ body: Data, device: PairedDevice.ID) async throws -> EditAnswers {
        let edits = try Self.edits(in: body)
        var answers: [EditAnswer] = []
        var changes: [LibraryChange] = []
        for (id, object) in edits {
            if let stored = try await library.appliedEditAnswer(device: device, id: id),
               let answer = try? JSONDecoder().decode(EditAnswer.self, from: Data(stored.utf8)) {
                answers.append(answer)
                continue
            }
            var answer = EditAnswer(id: id.uuidString.lowercased(), status: .applied)
            do {
                let outcome = try await apply(object)
                answer.version = outcome.version
                changes.append(outcome.change)
            } catch let refusal as Refusal {
                switch refusal {
                case .stale(let version):
                    answer.status = .stale
                    answer.version = version
                case .notFound:
                    answer.status = .notFound
                case .invalid(let message):
                    answer.status = .invalid
                    answer.message = message
                }
            } catch let error as MCPToolError {
                answer.status = .invalid
                answer.message = error.message
            }
            let encoded = String(decoding: try JSONEncoder().encode(answer), as: UTF8.self)
            try await library.recordAppliedEdit(device: device, id: id, answer: encoded, at: now())
            answers.append(answer)
        }
        if let change = Self.combined(changes) { await onChange?(change, device) }
        return EditAnswers(edit: answers)
    }

    // MARK: - The batch

    /// `{"edits": [{"id": "<uuid>", "kind": "…", …}, …]}`, each edit with an
    /// id. Anything else refuses the whole request: without an id there is
    /// no way to say which edit an answer is for.
    private static func edits(in body: Data) throws -> [(UUID, [String: JSONValue])] {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: body),
              let object = value.objectValue, Set(object.keys) == ["edits"],
              let list = object["edits"]?.arrayValue else {
            throw EndpointFailure.invalid("edits")
        }
        guard (1...maximumEdits).contains(list.count) else { throw EndpointFailure.invalid("edits") }
        var seen = Set<UUID>()
        return try list.map { item in
            guard let edit = item.objectValue, let text = edit["id"]?.stringValue,
                  text == text.lowercased(), let id = UUID(uuidString: text),
                  seen.insert(id).inserted else {
                throw EndpointFailure.invalid("edits")
            }
            return (id, edit)
        }
    }

    // MARK: - One edit

    private enum Refusal: Error {
        case stale(Int64)
        case notFound
        case invalid(String)
    }

    private struct Outcome {
        var change: LibraryChange
        var version: Int64?
    }

    private enum Kind: String, CaseIterable {
        case setLiked
        case createPlaylist, renamePlaylist, deletePlaylist, movePlaylist
        case addSongs, removeSongs, moveSongs
        case createFolder, renameFolder, deleteFolder
        case saveCatalog, deleteCatalog
        case saveMemory, deleteMemory

        /// What each kind takes besides `id` and `kind`.
        var arguments: Set<String> {
            switch self {
            case .setLiked: ["songs", "liked"]
            case .createPlaylist: ["playlist", "name", "folder"]
            case .renamePlaylist: ["playlist", "name", "base"]
            case .deletePlaylist: ["playlist", "base"]
            case .movePlaylist: ["playlist", "folder"]
            case .addSongs: ["playlist", "songs"]
            case .removeSongs: ["playlist", "positions", "base"]
            case .moveSongs: ["playlist", "positions", "to", "base"]
            case .createFolder: ["folder", "name"]
            case .renameFolder: ["folder", "name"]
            case .deleteFolder: ["folder"]
            case .saveCatalog: ["catalog", "name", "rules", "base"]
            case .deleteCatalog: ["catalog", "base"]
            case .saveMemory: ["memory", "text", "album", "song", "base"]
            case .deleteMemory: ["memory", "base"]
            }
        }
    }

    private func apply(_ edit: [String: JSONValue]) async throws -> Outcome {
        guard let name = edit["kind"]?.stringValue, let kind = Kind(rawValue: name) else {
            throw Refusal.invalid("“kind” must be one of: "
                + Kind.allCases.map(\.rawValue).joined(separator: ", ") + ".")
        }
        let arguments = try MCPArguments(edit, allowed: kind.arguments.union(["id", "kind"]))
        switch kind {
        case .setLiked: return try await setLiked(arguments)
        case .createPlaylist: return try await createPlaylist(arguments)
        case .renamePlaylist: return try await renamePlaylist(arguments)
        case .deletePlaylist: return try await deletePlaylist(arguments)
        case .movePlaylist: return try await movePlaylist(arguments)
        case .addSongs: return try await addSongs(arguments)
        case .removeSongs: return try await removeSongs(arguments)
        case .moveSongs: return try await moveSongs(arguments)
        case .createFolder: return try await createFolder(arguments)
        case .renameFolder: return try await renameFolder(arguments)
        case .deleteFolder: return try await deleteFolder(arguments)
        case .saveCatalog: return try await saveCatalog(arguments)
        case .deleteCatalog: return try await deleteCatalog(arguments)
        case .saveMemory: return try await saveMemory(arguments)
        case .deleteMemory: return try await deleteMemory(arguments)
        }
    }

    // MARK: Likes

    private func setLiked(_ arguments: MCPArguments) async throws -> Outcome {
        let songs = try Self.songs(arguments)
        guard let liked = try arguments.bool("liked") else { throw Refusal.invalid("“liked” is required.") }
        // Songs that have left the library are skipped by the store: an
        // edit queued while the Mac was away still likes what remains.
        try await library.setLiked(liked, trackIDs: songs)
        let what = Self.count(Set(songs).count)
        return Outcome(change: .init([.likes], liked ? "Liked \(what)" : "Unliked \(what)"))
    }

    // MARK: Playlists

    private func createPlaylist(_ arguments: MCPArguments) async throws -> Outcome {
        let id = try Self.id(arguments, "playlist", WireID.playlist(from:))
        let name = try LibraryWriteTools.name(arguments)
        guard try await playlist(id) == nil else {
            throw Refusal.invalid("A playlist already has this id.")
        }
        // A folder deleted on the Mac while the edit waited is no reason to
        // lose the playlist: it goes at the top level instead.
        var folder: PlaylistFolder?
        if let folderID = try Self.optionalID(arguments, "folder", WireID.playlistFolder(from:)) {
            folder = try await library.playlistFolders().first { $0.id == folderID }
        }
        try await library.createPlaylist(id: id, named: name)
        if let folder { try await library.movePlaylist(id, toFolder: folder.id) }
        return Outcome(change: .init(folder == nil ? [.playlists] : [.playlists, .folders],
                                     "Created the playlist “\(name)”"),
                       version: try await version(ofPlaylist: id))
    }

    private func renamePlaylist(_ arguments: MCPArguments) async throws -> Outcome {
        let playlist = try await existingPlaylist(arguments)
        let name = try LibraryWriteTools.name(arguments)
        try Self.check(arguments, against: EditVersion.of(playlist.updatedAt))
        try await library.renamePlaylist(playlist.id, to: name)
        return Outcome(change: .init([.playlists], "Renamed “\(playlist.name)” to “\(name)”"),
                       version: try await version(ofPlaylist: playlist.id))
    }

    private func deletePlaylist(_ arguments: MCPArguments) async throws -> Outcome {
        let playlist = try await existingPlaylist(arguments)
        try Self.check(arguments, against: EditVersion.of(playlist.updatedAt))
        try await library.deletePlaylist(playlist.id)
        return Outcome(change: .init([.playlists], "Deleted the playlist “\(playlist.name)”"))
    }

    /// No version: filing a playlist doesn't depend on its contents, and the
    /// sidebar shows where it ended up.
    private func movePlaylist(_ arguments: MCPArguments) async throws -> Outcome {
        let playlist = try await existingPlaylist(arguments)
        var folder: PlaylistFolder?
        if let folderID = try Self.optionalID(arguments, "folder", WireID.playlistFolder(from:)) {
            guard let found = try await library.playlistFolders().first(where: { $0.id == folderID }) else {
                throw Refusal.notFound
            }
            folder = found
        }
        try await library.movePlaylist(playlist.id, toFolder: folder?.id)
        let place = folder.map { "“\($0.name)”" } ?? "the top level"
        return Outcome(change: .init([.playlists, .folders], "Moved “\(playlist.name)” to \(place)"),
                       version: try await version(ofPlaylist: playlist.id))
    }

    /// No version: songs go on the end, which is right whatever happened to
    /// the rest of the playlist.
    private func addSongs(_ arguments: MCPArguments) async throws -> Outcome {
        let playlist = try await existingPlaylist(arguments)
        let songs = try Self.songs(arguments)
        try await library.addTracks(songs, to: playlist.id)
        return Outcome(change: .init([.playlists], "Added \(Self.count(songs.count)) to “\(playlist.name)”"),
                       version: try await version(ofPlaylist: playlist.id))
    }

    private func removeSongs(_ arguments: MCPArguments) async throws -> Outcome {
        let playlist = try await existingPlaylist(arguments)
        // The version before the positions: once the playlist has changed,
        // positions are no longer worth checking, only refusing.
        try Self.check(arguments, against: EditVersion.of(playlist.updatedAt))
        let offsets = try LibraryWriteTools.positions(arguments, in: playlist)
        try await library.removeTracks(atOffsets: offsets, from: playlist.id)
        return Outcome(change: .init([.playlists], "Removed \(Self.count(offsets.count)) from “\(playlist.name)”"),
                       version: try await version(ofPlaylist: playlist.id))
    }

    private func moveSongs(_ arguments: MCPArguments) async throws -> Outcome {
        let playlist = try await existingPlaylist(arguments)
        try Self.check(arguments, against: EditVersion.of(playlist.updatedAt))
        let offsets = try LibraryWriteTools.positions(arguments, in: playlist)
        guard let destination = try arguments.int("to", in: 0...playlist.trackIDs.count) else {
            throw Refusal.invalid("“to” is required.")
        }
        try await library.moveTracks(fromOffsets: offsets, toOffset: destination, in: playlist.id)
        return Outcome(change: .init([.playlists], "Reordered “\(playlist.name)”"),
                       version: try await version(ofPlaylist: playlist.id))
    }

    // MARK: Folders
    //
    // Folders keep no date, so their edits carry no version: the last
    // rename wins, and deleting a folder leaves its playlists in place.

    private func createFolder(_ arguments: MCPArguments) async throws -> Outcome {
        let id = try Self.id(arguments, "folder", WireID.playlistFolder(from:))
        let name = try LibraryWriteTools.name(arguments)
        guard try await library.playlistFolders().first(where: { $0.id == id }) == nil else {
            throw Refusal.invalid("A folder already has this id.")
        }
        try await library.createPlaylistFolder(id: id, named: name)
        return Outcome(change: .init([.folders], "Created the folder “\(name)”"))
    }

    private func renameFolder(_ arguments: MCPArguments) async throws -> Outcome {
        let folder = try await existingFolder(arguments)
        let name = try LibraryWriteTools.name(arguments)
        try await library.renamePlaylistFolder(folder.id, to: name)
        return Outcome(change: .init([.folders], "Renamed the folder “\(folder.name)” to “\(name)”"))
    }

    private func deleteFolder(_ arguments: MCPArguments) async throws -> Outcome {
        let folder = try await existingFolder(arguments)
        try await library.deletePlaylistFolder(folder.id)
        return Outcome(change: .init([.folders, .playlists], "Deleted the folder “\(folder.name)”"))
    }

    // MARK: Catalogs

    /// Without `base`, a new catalog under the id given; with it, a change to
    /// the catalog that version names.
    private func saveCatalog(_ arguments: MCPArguments) async throws -> Outcome {
        let id = try Self.id(arguments, "catalog", WireID.catalog(from:))
        let name = try LibraryWriteTools.name(arguments)
        let definition = try CatalogInput.definition(from: Self.storeRules(arguments.raw("rules")))
        _ = try await CatalogInput.context(for: definition, in: library)
        let existing = try await library.catalogs().first { $0.id == id }
        let date = now()
        let catalog: Catalog
        if arguments.raw("base") == nil {
            // An id already taken means another edit got there first.
            if let existing { throw Refusal.stale(EditVersion.of(existing.updatedAt)) }
            catalog = Catalog(id: id, name: name, definition: definition, createdAt: date, updatedAt: date)
        } else {
            guard var existing else { throw Refusal.notFound }
            try Self.check(arguments, against: EditVersion.of(existing.updatedAt))
            existing.name = name
            existing.definition = definition
            existing.updatedAt = date
            catalog = existing
        }
        try await library.saveCatalog(catalog)
        return Outcome(change: .init([.catalogs], "\(existing == nil ? "Created" : "Changed") the catalog “\(name)”"),
                       version: EditVersion.of(date))
    }

    private func deleteCatalog(_ arguments: MCPArguments) async throws -> Outcome {
        let id = try Self.id(arguments, "catalog", WireID.catalog(from:))
        guard let catalog = try await library.catalogs().first(where: { $0.id == id }) else {
            throw Refusal.notFound
        }
        try Self.check(arguments, against: EditVersion.of(catalog.updatedAt))
        try await library.deleteCatalog(id)
        return Outcome(change: .init([.catalogs], "Deleted the catalog “\(catalog.name)”"))
    }

    /// The rules as the wire spells them, with a playlist rule's `pl-…` id
    /// turned into the store's, which `CatalogInput` reads.
    private static func storeRules(_ value: JSONValue?) throws -> JSONValue? {
        guard var object = value?.objectValue, let rules = object["rules"]?.arrayValue else { return value }
        object["rules"] = .array(try rules.map { rule in
            guard var fields = rule.objectValue, fields["field"]?.stringValue == CatalogRule.Field.playlist.rawValue,
                  let text = fields["text"]?.stringValue else { return rule }
            guard let id = WireID.playlist(from: text) else {
                throw Refusal.invalid("A playlist rule names its playlist by its id.")
            }
            fields["text"] = .string(id.uuidString)
            return .object(fields)
        })
        return .object(object)
    }

    // MARK: Memories

    /// Without `base`, a new memory about `album` (an album id) or `song` (a
    /// song id); with it, new text for the memory that version names.
    private func saveMemory(_ arguments: MCPArguments) async throws -> Outcome {
        let id = try Self.id(arguments, "memory", WireID.memory(from:))
        let text = try LibraryWriteTools.memoryText(arguments)
        let existing = try await library.memories().first { $0.id == id }
        let date = now()
        let memory: Memory
        if arguments.raw("base") == nil {
            if let existing { throw Refusal.stale(EditVersion.of(existing.updatedAt)) }
            let subject: Memory.Subject
            switch (try arguments.string("album"), try arguments.string("song")) {
            case (let album?, nil):
                guard let key = try await library.albumKey(forStableID: album),
                      try await library.album(for: key) != nil else { throw Refusal.notFound }
                subject = .album(key)
            case (nil, let song?):
                guard let trackID = WireID.track(from: song),
                      let track = try await library.track(withID: trackID) else { throw Refusal.notFound }
                subject = Memory.Subject(track: track)
            default:
                throw Refusal.invalid("A new memory takes either “album” or “song”.")
            }
            memory = Memory(id: id, subject: subject, text: text, createdAt: date)
        } else {
            guard arguments.raw("album") == nil, arguments.raw("song") == nil else {
                throw Refusal.invalid("A memory's subject cannot be changed.")
            }
            guard var existing else { throw Refusal.notFound }
            try Self.check(arguments, against: EditVersion.of(existing.updatedAt))
            existing.text = text
            existing.updatedAt = date
            memory = existing
        }
        try await library.saveMemory(memory)
        let about = memory.subject.trackTitle ?? memory.subject.albumKey.title
        return Outcome(change: .init([.memories], "\(existing == nil ? "Saved" : "Changed") a memory for “\(about)”"),
                       version: EditVersion.of(date))
    }

    private func deleteMemory(_ arguments: MCPArguments) async throws -> Outcome {
        let id = try Self.id(arguments, "memory", WireID.memory(from:))
        guard let memory = try await library.memories().first(where: { $0.id == id }) else {
            throw Refusal.notFound
        }
        try Self.check(arguments, against: EditVersion.of(memory.updatedAt))
        try await library.deleteMemory(id)
        let about = memory.subject.trackTitle ?? memory.subject.albumKey.title
        return Outcome(change: .init([.memories], "Deleted a memory for “\(about)”"))
    }

    // MARK: - Pieces

    private func playlist(_ id: Playlist.ID) async throws -> Playlist? {
        try await library.playlists().first { $0.id == id }
    }

    private func existingPlaylist(_ arguments: MCPArguments) async throws -> Playlist {
        let id = try Self.id(arguments, "playlist", WireID.playlist(from:))
        guard let playlist = try await playlist(id) else { throw Refusal.notFound }
        return playlist
    }

    private func existingFolder(_ arguments: MCPArguments) async throws -> PlaylistFolder {
        let id = try Self.id(arguments, "folder", WireID.playlistFolder(from:))
        guard let folder = try await library.playlistFolders().first(where: { $0.id == id }) else {
            throw Refusal.notFound
        }
        return folder
    }

    private func version(ofPlaylist id: Playlist.ID) async throws -> Int64? {
        try await playlist(id).map { EditVersion.of($0.updatedAt) }
    }

    /// Refuses an edit made against any version but `current`.
    private static func check(_ arguments: MCPArguments, against current: Int64) throws {
        guard let base = try arguments.int("base", in: 0...Int.max) else {
            throw Refusal.invalid("“base” is required.")
        }
        guard Int64(base) == current else { throw Refusal.stale(current) }
    }

    private static func id(_ arguments: MCPArguments, _ name: String,
                           _ parse: (String) -> UUID?) throws -> UUID {
        guard let id = try optionalID(arguments, name, parse) else {
            throw Refusal.invalid("“\(name)” is required.")
        }
        return id
    }

    private static func optionalID(_ arguments: MCPArguments, _ name: String,
                                   _ parse: (String) -> UUID?) throws -> UUID? {
        guard let text = try arguments.string(name) else { return nil }
        guard let id = parse(text) else { throw Refusal.invalid("“\(name)” is not a \(name) id.") }
        return id
    }

    /// Song ids, checked for shape. Whether each is still in the library is
    /// the store's to decide, and it skips the ones that are not.
    private static func songs(_ arguments: MCPArguments) throws -> [Track.ID] {
        guard let values = arguments.raw("songs")?.arrayValue, !values.isEmpty else {
            throw Refusal.invalid("“songs” must be a list of at least one song id.")
        }
        guard values.count <= LibraryWriteTools.maximumTrackIDs else {
            throw Refusal.invalid("“songs” takes at most \(LibraryWriteTools.maximumTrackIDs) ids.")
        }
        return try values.map { value in
            guard let text = value.stringValue, let id = WireID.track(from: text) else {
                throw Refusal.invalid("“songs” holds something that is not a song id.")
            }
            return id
        }
    }

    /// One change for the window per batch, so a device catching up on a
    /// queue of edits doesn't flash a notice for each.
    private static func combined(_ changes: [LibraryChange]) -> LibraryChange? {
        guard let first = changes.first else { return nil }
        guard changes.count > 1 else { return first }
        return LibraryChange(changes.reduce(into: []) { $0.formUnion($1.parts) },
                             "Made \(changes.count) changes")
    }

    private static func count(_ n: Int) -> String { n == 1 ? "1 track" : "\(n) tracks" }
}
