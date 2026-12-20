import Foundation
import CadenceCore

/// The library as the server describes it, decoded from the OpenSubsonic
/// wire format.
///
/// Field names are the protocol's. These are not CadenceCore's types: they
/// say what the server sent, with optional fields left optional, and the app
/// maps them onto its own models.
///
/// Decoding is lenient where the protocol is: a field the server leaves out
/// because it does not know it is nil, and a field this client does not know
/// is ignored, so a newer server that adds fields still decodes.

public struct RemoteArtistIndex: Decodable, Sendable, Equatable {
    /// The heading the server sorted the artists under: a letter, or `#`.
    public var name: String
    public var artist: [RemoteArtist]
}

public struct RemoteArtist: Decodable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var albumCount: Int?
    public var coverArt: String?
    /// Present from `artist(id:)`, absent in lists.
    public var album: [RemoteAlbum]?
}

public struct RemoteAlbum: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var artist: String?
    public var artistId: String?
    public var coverArt: String?
    public var songCount: Int
    /// Whole seconds.
    public var duration: Int
    /// ISO 8601. When the album was added to the library.
    public var created: String?
    public var year: Int?
    public var genre: String?
    /// Present from `album(id:)`, absent in lists.
    public var song: [RemoteSong]?
    /// True from `album(id:)` when the album has a history for
    /// `albumHistory(id:)`. Nil for an album without one, and from a Mac too
    /// old to share histories.
    public var cadenceHasHistory: Bool?
}

/// The `history.md` kept in an album's folder on the Mac, from
/// `getCadenceAlbumHistory`.
public struct RemoteAlbumHistory: Codable, Sendable, Equatable {
    /// The album's id, as `getAlbum` takes it.
    public var albumId: String
    /// The file as written, front matter and all.
    public var text: String
    /// ISO 8601. When the file last changed.
    public var changed: String
}

public struct RemoteSong: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var album: String?
    public var albumId: String?
    public var artist: String?
    public var artistId: String?
    /// The album artist's name. Older servers leave it out.
    public var displayAlbumArtist: String?
    public var track: Int?
    public var discNumber: Int?
    public var year: Int?
    public var genre: String?
    public var coverArt: String?
    /// Whole seconds.
    public var duration: Int?
    /// The file's extension, such as `flac`.
    public var suffix: String?
    public var contentType: String?
    /// kbps. Absent for lossless files.
    public var bitRate: Int?
    public var bitDepth: Int?
    public var samplingRate: Int?
    public var channelCount: Int?
    public var created: String?
    /// ISO 8601. Set only where the answer is about likes.
    public var starred: String?
    /// Absent for an untagged file, and from a Mac too old to send it.
    public var replayGain: RemoteReplayGain?
}

/// OpenSubsonic's `replayGain`: gains in decibels, peaks as linear
/// amplitude. Each is absent when the file has no tag for it.
public struct RemoteReplayGain: Codable, Sendable, Equatable {
    public var trackGain: Double?
    public var albumGain: Double?
    public var trackPeak: Double?
    public var albumPeak: Double?
    /// Set by other servers; Cadence's own Mac leaves them out.
    public var baseGain: Double?
    public var fallbackGain: Double?

    public init(trackGain: Double? = nil, albumGain: Double? = nil,
                trackPeak: Double? = nil, albumPeak: Double? = nil) {
        self.trackGain = trackGain
        self.albumGain = albumGain
        self.trackPeak = trackPeak
        self.albumPeak = albumPeak
    }
}

public struct RemotePlaylist: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var songCount: Int
    /// Whole seconds.
    public var duration: Int
    public var created: String?
    public var changed: String?
    public var coverArt: String?
    /// The id of the Mac's sidebar folder the playlist is filed under; nil
    /// at the top level, and from a Mac too old to share folders.
    public var cadenceFolderId: String?
    /// When the playlist last changed, in whole milliseconds: what an edit
    /// made against it sends back as `base`. Nil from a Mac too old to
    /// take edits.
    public var cadenceVersion: Int64?
    /// Present from `playlist(id:)`, absent in the list. In playlist order.
    public var entry: [RemoteSong]?
}

/// A folder in the Mac's sidebar. Its playlists are the ones whose
/// `cadenceFolderId` is its id. Folders do not nest, and may be empty.
public struct RemotePlaylistFolder: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// `getPlaylists`: every playlist, and the folders they are filed in.
public struct RemotePlaylistList: Sendable, Equatable {
    /// In the Mac's sidebar order, folders and top level together.
    public var playlists: [RemotePlaylist]
    /// In the Mac's order. Empty from a Mac too old to share folders.
    public var folders: [RemotePlaylistFolder]

    public init(playlists: [RemotePlaylist], folders: [RemotePlaylistFolder]) {
        self.playlists = playlists
        self.folders = folders
    }

    /// The playlists filed in `folder`, in the Mac's order.
    public func playlists(in folder: RemotePlaylistFolder.ID) -> [RemotePlaylist] {
        playlists.filter { $0.cadenceFolderId == folder }
    }

    /// The playlists in no folder the list knows, in the Mac's order. A
    /// playlist naming a folder that is not listed counts as top level, as
    /// the Mac's sidebar shows it.
    public var unfiled: [RemotePlaylist] {
        let known = Set(folders.map(\.id))
        return playlists.filter { $0.cadenceFolderId.map { !known.contains($0) } ?? true }
    }
}

public struct RemoteStarred: Decodable, Sendable, Equatable {
    public var artist: [RemoteArtist]
    public var album: [RemoteAlbum]
    public var song: [RemoteSong]

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // The protocol leaves an empty list out entirely.
        artist = try container.decodeIfPresent([RemoteArtist].self, forKey: .artist) ?? []
        album = try container.decodeIfPresent([RemoteAlbum].self, forKey: .album) ?? []
        song = try container.decodeIfPresent([RemoteSong].self, forKey: .song) ?? []
    }

    private enum CodingKeys: String, CodingKey { case artist, album, song }
}

public typealias RemoteSearchResult = RemoteStarred

/// A genre, grouped the way the Mac's Genres screen groups them: each album
/// under the tag most of its tracks carry.
public struct RemoteGenre: Decodable, Sendable, Equatable, Identifiable {
    /// The genre's name, which is also what `albums(.byGenre(_:))` takes.
    public var value: String
    public var songCount: Int?
    public var albumCount: Int?
    /// Up to four covers from the genre's albums. Older servers leave it out.
    public var cadenceCoverArt: [String]?

    public var id: String { value }
}

/// A catalog on the Mac: a shelf of albums picked out by rules, worked out
/// on the Mac.
public struct RemoteCatalog: Decodable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    /// The rules as one line: `Label is ECM and Decade is 1970s`.
    public var summary: String?
    public var albumCount: Int
    /// Up to four covers from the catalog's albums, for a tile.
    public var coverArt: [String]?
    /// ISO 8601. When the catalog's rules last changed.
    public var changed: String?
    /// The version an edit to the catalog sends back as `base`. Nil from a
    /// Mac too old to take edits.
    public var cadenceVersion: Int64?
    /// The rules themselves, from `catalog(id:)` only. Nil from a Mac too
    /// old to send them.
    public var cadenceRules: RemoteCatalogRules?
    /// Present from `catalog(id:)`, absent in the list. In the catalog's own
    /// order.
    public var album: [RemoteAlbum]?
}

/// A catalog's rules, as `getCadenceCatalog` sends them and `saveCatalog`
/// takes them. A playlist rule names its playlist by its `pl-` id.
public struct RemoteCatalogRules: Codable, Sendable, Equatable {
    public struct Rule: Codable, Sendable, Equatable {
        public var field: String
        public var op: String
        public var text: String?
        public var number: Int?
        public var upperNumber: Int?

        public init(field: String, op: String, text: String? = nil, number: Int? = nil,
                    upperNumber: Int? = nil) {
            self.field = field
            self.op = op
            self.text = text
            self.number = number
            self.upperNumber = upperNumber
        }
    }

    /// `all` or `any`.
    public var match: String
    public var sort: String
    public var rules: [Rule]

    public init(match: String, sort: String, rules: [Rule]) {
        self.match = match
        self.sort = sort
        self.rules = rules
    }
}

/// A note written beside a record on the Mac, from `getCadenceMemories`.
public struct RemoteMemory: Decodable, Sendable, Equatable, Identifiable {
    /// `me-…`.
    public var id: String
    /// The album's id, as `getAlbum` takes it. The album may have left the
    /// library.
    public var albumId: String
    public var album: String
    public var albumArtist: String
    public var year: Int?
    /// Set when the note is about one song on the album.
    public var songTitle: String?
    public var songArtist: String?
    public var text: String
    /// ISO 8601.
    public var created: String
    public var changed: String
    public var cadenceVersion: Int64
}

/// Which albums `albums(_:)` lists, and in what order. The ones the server
/// answers; it has no ratings or play counts by album, so the protocol's
/// "recent", "frequent" and "highest" lists are not offered.
public enum RemoteAlbumOrder: Sendable, Equatable, Hashable {
    case alphabeticalByName
    case alphabeticalByArtist
    /// Most recently added first.
    case newest
    case random
    /// Albums from these years, oldest first; newest first when `from` is
    /// later than `to`.
    case byYear(from: Int, to: Int)
    case byGenre(String)

    var parameters: [URLQueryItem] {
        switch self {
        case .alphabeticalByName: [.init(name: "type", value: "alphabeticalByName")]
        case .alphabeticalByArtist: [.init(name: "type", value: "alphabeticalByArtist")]
        case .newest: [.init(name: "type", value: "newest")]
        case .random: [.init(name: "type", value: "random")]
        case .byYear(let from, let to):
            [.init(name: "type", value: "byYear"),
             .init(name: "fromYear", value: String(from)),
             .init(name: "toYear", value: String(to))]
        case .byGenre(let genre):
            [.init(name: "type", value: "byGenre"), .init(name: "genre", value: genre)]
        }
    }
}

// MARK: - Envelope

/// `{"subsonic-response": {...}}`: the parts every answer has.
struct Envelope: Decodable {
    struct Body: Decodable {
        var status: String
        var serverVersion: String?
        var cadenceProtocolVersion: Int?
        /// Only on `ping`, and only from a Mac new enough to send it.
        var cadenceLibraryRevision: Int64?
        /// Only on `ping`: whether the Mac takes this device's edits. Nil
        /// from a Mac too old to take any.
        var cadenceCanEdit: Bool?
        var error: Failure?
    }
    struct Failure: Decodable {
        var code: Int
        var message: String?
    }
    var body: Body

    private enum CodingKeys: String, CodingKey { case body = "subsonic-response" }
}

/// The envelope's payload under one key, decoded as `Value`.
struct Payload<Value: Decodable>: Decodable {
    var value: Value

    init(from decoder: any Decoder) throws {
        let root = try decoder.container(keyedBy: AnyKey.self)
        let body = try root.nestedContainer(keyedBy: AnyKey.self, forKey: AnyKey("subsonic-response"))
        guard let key = decoder.userInfo[Self.keyInfo] as? String else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "No key"))
        }
        value = try body.decode(Value.self, forKey: AnyKey(key))
    }

    static var keyInfo: CodingUserInfoKey { CodingUserInfoKey(rawValue: "payloadKey")! }
}

struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ string: String) { stringValue = string }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

// Wrappers for answers whose list sits one level down.

struct ArtistsPayload: Decodable { var index: [RemoteArtistIndex]? }
struct AlbumListPayload: Decodable { var album: [RemoteAlbum]? }
struct PlaylistsPayload: Decodable {
    var playlist: [RemotePlaylist]?
    var cadenceFolder: [RemotePlaylistFolder]?
}
struct GenresPayload: Decodable { var genre: [RemoteGenre]? }
struct CatalogsPayload: Decodable { var catalog: [RemoteCatalog]? }
struct MemoriesPayload: Decodable { var memory: [RemoteMemory]? }

/// Permission to download one song without the API key, for a few hours.
public struct RemoteDownloadToken: Decodable, Sendable, Equatable {
    public var token: String
    /// ISO 8601.
    public var expires: String

    public var expiryDate: Date? { try? Date(expires, strategy: .iso8601) }
}

// MARK: - Lyrics

/// OpenSubsonic's `lyricsList`, from `getLyricsBySongId`.
struct LyricsListPayload: Decodable {
    var structuredLyrics: [RemoteLyrics]?
}

/// One set of lyrics for a song. Cadence's Mac sends at most one: the sidecar
/// beside the file.
public struct RemoteLyrics: Decodable, Sendable, Equatable {
    public struct Line: Decodable, Sendable, Equatable {
        /// Milliseconds from the start of the song. Absent in unsynced lyrics.
        public var start: Int?
        public var value: String
    }

    public var synced: Bool
    public var line: [Line]

    /// The lyrics as the apps draw them, or nil for a list with no lines.
    public var lyrics: Lyrics? {
        guard !line.isEmpty else { return nil }
        return Lyrics(lines: line.map {
            Lyrics.Line(start: synced ? $0.start.map { TimeInterval($0) / 1000 } : nil, text: $0.value)
        })
    }
}
