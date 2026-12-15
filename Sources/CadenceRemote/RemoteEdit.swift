import Foundation

/// One change to the Mac's library, as `applyCadenceEdits` takes it.
///
/// Everything is named by its wire id (`pl-…`, `tr-…`, `pf-…`, `ca-…`,
/// `me-…`). A device names what it creates itself, so an edit queued after a
/// create can refer to it before the Mac has seen it.
///
/// `base` is the item's `cadenceVersion` the edit was made against. The Mac
/// refuses the edit as stale when the item has changed since. Edits that are
/// right whatever happened meanwhile (liking, adding songs, creating, filing
/// a playlist, anything about a folder) carry none.
public struct RemoteEdit: Sendable, Equatable, Identifiable {
    /// The edit's own id. The Mac keeps its answer under it, so an edit sent
    /// twice is applied once.
    public var id: UUID
    public var kind: Kind

    public init(id: UUID = UUID(), _ kind: Kind) {
        self.id = id
        self.kind = kind
    }

    public enum Kind: Sendable, Equatable {
        case setLiked(songs: [String], liked: Bool)
        case createPlaylist(playlist: String, name: String, folder: String?)
        case renamePlaylist(playlist: String, name: String, base: Int64)
        case deletePlaylist(playlist: String, base: Int64)
        /// To the top level when `folder` is nil.
        case movePlaylist(playlist: String, folder: String?)
        case addSongs(playlist: String, songs: [String])
        /// Positions from 0, in the playlist as it was at `base`.
        case removeSongs(playlist: String, positions: [Int], base: Int64)
        /// `IndexSet.move` semantics: `to` is a position in the playlist
        /// before the move.
        case moveSongs(playlist: String, positions: [Int], to: Int, base: Int64)
        case createFolder(folder: String, name: String)
        case renameFolder(folder: String, name: String)
        case deleteFolder(folder: String)
        /// A new catalog without `base`; a change to an existing one with it.
        case saveCatalog(catalog: String, name: String, rules: RemoteCatalogRules, base: Int64?)
        case deleteCatalog(catalog: String, base: Int64)
        /// A new memory without `base`, about `album` (an album id) or `song`
        /// (a song id); new text for an existing one with it.
        case saveMemory(memory: String, text: String, album: String?, song: String?, base: Int64?)
        case deleteMemory(memory: String, base: Int64)
    }

    /// The wire id of the item the edit is about.
    public var subject: String {
        switch kind {
        case .setLiked(let songs, _): songs.first ?? ""
        case .createPlaylist(let id, _, _), .renamePlaylist(let id, _, _), .deletePlaylist(let id, _),
             .movePlaylist(let id, _), .addSongs(let id, _), .removeSongs(let id, _, _),
             .moveSongs(let id, _, _, _):
            id
        case .createFolder(let id, _), .renameFolder(let id, _), .deleteFolder(let id): id
        case .saveCatalog(let id, _, _, _), .deleteCatalog(let id, _): id
        case .saveMemory(let id, _, _, _, _), .deleteMemory(let id, _): id
        }
    }

    /// The version the edit was made against, when it carries one.
    public var base: Int64? {
        switch kind {
        case .renamePlaylist(_, _, let base), .deletePlaylist(_, let base),
             .removeSongs(_, _, let base), .moveSongs(_, _, _, let base),
             .deleteCatalog(_, let base), .deleteMemory(_, let base):
            base
        case .saveCatalog(_, _, _, let base), .saveMemory(_, _, _, _, let base):
            base
        default:
            nil
        }
    }

    /// The same edit made against `version` instead.
    func rebased(on version: Int64) -> RemoteEdit {
        var edit = self
        switch kind {
        case .renamePlaylist(let p, let n, _): edit.kind = .renamePlaylist(playlist: p, name: n, base: version)
        case .deletePlaylist(let p, _): edit.kind = .deletePlaylist(playlist: p, base: version)
        case .removeSongs(let p, let at, _): edit.kind = .removeSongs(playlist: p, positions: at, base: version)
        case .moveSongs(let p, let at, let to, _):
            edit.kind = .moveSongs(playlist: p, positions: at, to: to, base: version)
        case .saveCatalog(let c, let n, let r, .some):
            edit.kind = .saveCatalog(catalog: c, name: n, rules: r, base: version)
        case .deleteCatalog(let c, _): edit.kind = .deleteCatalog(catalog: c, base: version)
        case .saveMemory(let m, let t, let a, let s, .some):
            edit.kind = .saveMemory(memory: m, text: t, album: a, song: s, base: version)
        case .deleteMemory(let m, _): edit.kind = .deleteMemory(memory: m, base: version)
        default: break
        }
        return edit
    }
}

// MARK: - Wire form

extension RemoteEdit: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, kind, songs, liked, playlist, name, folder, base, positions, to
        case catalog, rules, memory, text, album, song
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id.uuidString.lowercased(), forKey: .id)
        switch kind {
        case .setLiked(let songs, let liked):
            try c.encode("setLiked", forKey: .kind)
            try c.encode(songs, forKey: .songs)
            try c.encode(liked, forKey: .liked)
        case .createPlaylist(let playlist, let name, let folder):
            try c.encode("createPlaylist", forKey: .kind)
            try c.encode(playlist, forKey: .playlist)
            try c.encode(name, forKey: .name)
            try c.encodeIfPresent(folder, forKey: .folder)
        case .renamePlaylist(let playlist, let name, let base):
            try c.encode("renamePlaylist", forKey: .kind)
            try c.encode(playlist, forKey: .playlist)
            try c.encode(name, forKey: .name)
            try c.encode(base, forKey: .base)
        case .deletePlaylist(let playlist, let base):
            try c.encode("deletePlaylist", forKey: .kind)
            try c.encode(playlist, forKey: .playlist)
            try c.encode(base, forKey: .base)
        case .movePlaylist(let playlist, let folder):
            try c.encode("movePlaylist", forKey: .kind)
            try c.encode(playlist, forKey: .playlist)
            try c.encodeIfPresent(folder, forKey: .folder)
        case .addSongs(let playlist, let songs):
            try c.encode("addSongs", forKey: .kind)
            try c.encode(playlist, forKey: .playlist)
            try c.encode(songs, forKey: .songs)
        case .removeSongs(let playlist, let positions, let base):
            try c.encode("removeSongs", forKey: .kind)
            try c.encode(playlist, forKey: .playlist)
            try c.encode(positions, forKey: .positions)
            try c.encode(base, forKey: .base)
        case .moveSongs(let playlist, let positions, let to, let base):
            try c.encode("moveSongs", forKey: .kind)
            try c.encode(playlist, forKey: .playlist)
            try c.encode(positions, forKey: .positions)
            try c.encode(to, forKey: .to)
            try c.encode(base, forKey: .base)
        case .createFolder(let folder, let name):
            try c.encode("createFolder", forKey: .kind)
            try c.encode(folder, forKey: .folder)
            try c.encode(name, forKey: .name)
        case .renameFolder(let folder, let name):
            try c.encode("renameFolder", forKey: .kind)
            try c.encode(folder, forKey: .folder)
            try c.encode(name, forKey: .name)
        case .deleteFolder(let folder):
            try c.encode("deleteFolder", forKey: .kind)
            try c.encode(folder, forKey: .folder)
        case .saveCatalog(let catalog, let name, let rules, let base):
            try c.encode("saveCatalog", forKey: .kind)
            try c.encode(catalog, forKey: .catalog)
            try c.encode(name, forKey: .name)
            try c.encode(rules, forKey: .rules)
            try c.encodeIfPresent(base, forKey: .base)
        case .deleteCatalog(let catalog, let base):
            try c.encode("deleteCatalog", forKey: .kind)
            try c.encode(catalog, forKey: .catalog)
            try c.encode(base, forKey: .base)
        case .saveMemory(let memory, let text, let album, let song, let base):
            try c.encode("saveMemory", forKey: .kind)
            try c.encode(memory, forKey: .memory)
            try c.encode(text, forKey: .text)
            try c.encodeIfPresent(album, forKey: .album)
            try c.encodeIfPresent(song, forKey: .song)
            try c.encodeIfPresent(base, forKey: .base)
        case .deleteMemory(let memory, let base):
            try c.encode("deleteMemory", forKey: .kind)
            try c.encode(memory, forKey: .memory)
            try c.encode(base, forKey: .base)
        }
    }

    /// Reads back what `encode(to:)` wrote, for the queue kept on disk.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let id = UUID(uuidString: try c.decode(String.self, forKey: .id)) else {
            throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "Not a UUID")
        }
        self.id = id
        func string(_ key: CodingKeys) throws -> String { try c.decode(String.self, forKey: key) }
        func base() throws -> Int64 { try c.decode(Int64.self, forKey: .base) }
        let optionalBase = try c.decodeIfPresent(Int64.self, forKey: .base)
        switch try string(.kind) {
        case "setLiked":
            kind = .setLiked(songs: try c.decode([String].self, forKey: .songs),
                             liked: try c.decode(Bool.self, forKey: .liked))
        case "createPlaylist":
            kind = .createPlaylist(playlist: try string(.playlist), name: try string(.name),
                                   folder: try c.decodeIfPresent(String.self, forKey: .folder))
        case "renamePlaylist":
            kind = .renamePlaylist(playlist: try string(.playlist), name: try string(.name), base: try base())
        case "deletePlaylist":
            kind = .deletePlaylist(playlist: try string(.playlist), base: try base())
        case "movePlaylist":
            kind = .movePlaylist(playlist: try string(.playlist),
                                 folder: try c.decodeIfPresent(String.self, forKey: .folder))
        case "addSongs":
            kind = .addSongs(playlist: try string(.playlist), songs: try c.decode([String].self, forKey: .songs))
        case "removeSongs":
            kind = .removeSongs(playlist: try string(.playlist),
                                positions: try c.decode([Int].self, forKey: .positions), base: try base())
        case "moveSongs":
            kind = .moveSongs(playlist: try string(.playlist),
                              positions: try c.decode([Int].self, forKey: .positions),
                              to: try c.decode(Int.self, forKey: .to), base: try base())
        case "createFolder":
            kind = .createFolder(folder: try string(.folder), name: try string(.name))
        case "renameFolder":
            kind = .renameFolder(folder: try string(.folder), name: try string(.name))
        case "deleteFolder":
            kind = .deleteFolder(folder: try string(.folder))
        case "saveCatalog":
            kind = .saveCatalog(catalog: try string(.catalog), name: try string(.name),
                                rules: try c.decode(RemoteCatalogRules.self, forKey: .rules), base: optionalBase)
        case "deleteCatalog":
            kind = .deleteCatalog(catalog: try string(.catalog), base: try base())
        case "saveMemory":
            kind = .saveMemory(memory: try string(.memory), text: try string(.text),
                               album: try c.decodeIfPresent(String.self, forKey: .album),
                               song: try c.decodeIfPresent(String.self, forKey: .song), base: optionalBase)
        case "deleteMemory":
            kind = .deleteMemory(memory: try string(.memory), base: try base())
        case let other:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: c,
                                                   debugDescription: "Unknown kind \(other)")
        }
    }
}

// MARK: - Answers

/// What the Mac said about one edit.
public struct RemoteEditAnswer: Decodable, Sendable, Equatable {
    public enum Status: String, Decodable, Sendable {
        /// Made. `version` is the item's new version, where it has one.
        case applied
        /// The item changed on the Mac after this device last read it.
        /// `version` is its version now.
        case stale
        /// The item is no longer in the library.
        case notFound
        /// The Mac refused the edit as malformed or against a rule.
        /// `message` says which.
        case invalid
    }

    /// The edit's id, lowercase, as it was sent.
    public var id: String
    public var status: Status
    public var message: String?
    public var version: Int64?

    public init(id: String, status: Status, message: String? = nil, version: Int64? = nil) {
        self.id = id
        self.status = status
        self.message = message
        self.version = version
    }
}

struct EditAnswersPayload: Decodable { var edit: [RemoteEditAnswer]? }
