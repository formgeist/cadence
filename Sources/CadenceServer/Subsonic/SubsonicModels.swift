import Foundation
import CadenceCore
import CadenceLibrary

/// The Cadence library, as the OpenSubsonic API describes one.
///
/// Field names are the protocol's, not ours. An optional field that is nil is
/// left out of the JSON, which is how the protocol spells "unknown".
///
/// **No field carries a file path.** The protocol's `path` is optional and
/// omitted. A song says what kind of file it is (`suffix`, `contentType`) and
/// nothing about where it lives.

// MARK: - Ids

/// The ids that go on the wire. Each kind has a prefix, so an id handed to
/// the wrong endpoint fails to parse instead of finding something else.
/// Package-wide so `LocalLibrary` can turn the ids its screens show back
/// into the store's when the library on a phone is edited.
package enum WireID {
    package static func song(_ id: Track.ID) -> String { "tr-" + id.uuidString.lowercased() }
    package static func playlist(_ id: Playlist.ID) -> String { "pl-" + id.uuidString.lowercased() }

    package static func playlist(from wire: String) -> Playlist.ID? {
        uuid(from: wire, prefix: "pl-")
    }

    static func playlistFolder(_ id: PlaylistFolder.ID) -> String { "pf-" + id.uuidString.lowercased() }

    static func playlistFolder(from wire: String) -> PlaylistFolder.ID? {
        uuid(from: wire, prefix: "pf-")
    }

    package static func memory(_ id: Memory.ID) -> String { "me-" + id.uuidString.lowercased() }

    package static func memory(from wire: String) -> Memory.ID? {
        uuid(from: wire, prefix: "me-")
    }

    package static func catalog(_ id: Catalog.ID) -> String { "ca-" + id.uuidString.lowercased() }

    package static func catalog(from wire: String) -> Catalog.ID? {
        uuid(from: wire, prefix: "ca-")
    }

    /// The track a song id names, or nil for anything that is not one. The
    /// id is parsed into a UUID before it goes near the store, so only a
    /// well-formed id ever becomes a query argument.
    package static func track(from wire: String) -> Track.ID? {
        uuid(from: wire, prefix: "tr-")
    }

    private static func uuid(from wire: String, prefix: String) -> UUID? {
        guard wire.hasPrefix(prefix) else { return nil }
        let body = String(wire.dropFirst(prefix.count))
        // `UUID(uuidString:)` accepts either case; ids are issued lowercase,
        // and only an id exactly as issued is accepted back.
        guard body == body.lowercased() else { return nil }
        return UUID(uuidString: body)
    }
}

/// What a device sends back to say which state of a playlist, catalog or
/// memory its edit was made against: the row's `updatedAt` in whole
/// milliseconds, 0 for a playlist older than the record. An edit whose
/// version is no longer the row's is refused as stale.
///
/// Milliseconds rather than the protocol's ISO dates, which keep whole
/// seconds: two edits in one second would otherwise read as the same
/// version.
package enum EditVersion {
    package static func of(_ date: Date?) -> Int64 {
        guard let date else { return 0 }
        return Int64((date.timeIntervalSince1970 * 1000).rounded(.down))
    }
}

// MARK: - Models

struct MusicFolders: Encodable, Sendable {
    struct Folder: Encodable, Sendable {
        var id: Int
        var name: String
    }
    var musicFolder: [Folder]
}

struct ArtistIndexes: Encodable, Sendable {
    struct Index: Encodable, Sendable {
        var name: String
        var artist: [ArtistItem]
    }
    var ignoredArticles: String
    var index: [Index]
}

struct ArtistItem: Encodable, Sendable {
    var id: String
    var name: String
    var albumCount: Int
    var coverArt: String?
    /// Present on `getArtist`, absent in lists.
    var album: [AlbumItem]?

    init(_ artist: Artist, coverArt: Artwork.ID?, albums: [AlbumItem]? = nil) {
        id = artist.stableID
        name = artist.name
        albumCount = artist.albumCount
        self.coverArt = coverArt
        album = albums
    }
}

struct AlbumItem: Encodable, Sendable {
    var id: String
    var name: String
    var artist: String
    var artistId: String
    var coverArt: String?
    var songCount: Int
    /// Whole seconds.
    var duration: Int
    var created: String
    var year: Int?
    var genre: String?
    /// Present on `getAlbum`, absent in lists.
    var song: [SongItem]?
    /// Cadence's own, on `getAlbum`: true when the album has a history to
    /// fetch with `getCadenceAlbumHistory`, absent when it has none.
    var cadenceHasHistory: Bool?

    init(_ summary: SQLiteLibraryStore.AlbumSummary) {
        id = summary.key.stableID
        name = summary.key.title
        artist = summary.key.albumArtist
        artistId = StableID.artist(named: summary.key.albumArtist)
        coverArt = summary.artworkID
        songCount = summary.trackCount
        duration = Int(summary.duration.rounded())
        created = Timestamp.string(summary.dateAdded)
        year = summary.key.year
        genre = summary.genres.first
    }

    /// With its songs, as `getAlbum` answers; without, as a list entry.
    init(_ album: Album, includingSongs: Bool = true) {
        id = album.stableID
        name = album.title
        artist = album.albumArtist
        artistId = StableID.artist(named: album.albumArtist)
        coverArt = album.artworkID
        songCount = album.trackCount
        duration = Int(album.duration.rounded())
        created = Timestamp.string(album.dateAdded)
        year = album.year
        genre = album.tracks.compactMap(\.genre).sorted().first
        song = includingSongs ? album.discs.flatMap(\.tracks).map { SongItem($0) } : nil
    }
}

struct SongItem: Encodable, Sendable {
    var id: String
    /// The album, which is a song's parent in the protocol's folder model.
    var parent: String
    var isDir = false
    var isVideo = false
    var type = "music"
    var title: String
    var album: String
    var albumId: String
    var artist: String
    /// The album artist's id: artists are listed by album artist, so that is
    /// the artist a client can open.
    var artistId: String
    /// The album artist's name, an OpenSubsonic field. Without it a client
    /// listing songs on their own, as the Mac client does to build its
    /// library, would file each compilation track under its performer.
    var displayAlbumArtist: String
    var track: Int?
    var discNumber: Int?
    var year: Int?
    var genre: String?
    var coverArt: String?
    var duration: Int
    var suffix: String
    var contentType: String
    /// kbps. Left out for lossless files, where the library does not record one.
    var bitRate: Int?
    var bitDepth: Int?
    var samplingRate: Int
    var channelCount: Int
    var created: String
    /// When the song was liked. Set only where the answer is about likes.
    var starred: String?
    /// OpenSubsonic's ReplayGain, left out for an untagged file, so a client
    /// can play every track at a like loudness.
    var replayGain: ReplayGainItem?

    init(_ track: Track, starred: Date? = nil) {
        self.starred = starred.map(Timestamp.string)
        id = WireID.song(track.id)
        parent = track.albumKey.stableID
        title = track.title
        album = track.albumTitle
        albumId = track.albumKey.stableID
        artist = track.artist
        artistId = StableID.artist(named: track.albumArtist)
        displayAlbumArtist = track.albumArtist
        self.track = track.trackNumber
        discNumber = track.discNumber
        year = track.year
        genre = track.genre
        coverArt = track.artworkID
        duration = Int(track.duration.rounded())
        // The extension is all a client learns of the file's name.
        suffix = track.url.pathExtension.lowercased()
        contentType = MediaType.audio(forExtension: suffix)
        bitRate = track.format.bitRate
        bitDepth = track.format.bitDepth
        samplingRate = Int(track.format.sampleRate)
        channelCount = track.format.channelCount
        created = Timestamp.string(track.dateAdded)
        replayGain = track.replayGain.map(ReplayGainItem.init)
    }
}

/// A song's ReplayGain as OpenSubsonic names it: gains in decibels, peaks
/// as linear amplitude. A value the file has no tag for is left out.
struct ReplayGainItem: Encodable, Sendable {
    var trackGain: Double?
    var albumGain: Double?
    var trackPeak: Double?
    var albumPeak: Double?

    init(_ gain: ReplayGain) {
        trackGain = gain.trackGain
        albumGain = gain.albumGain
        trackPeak = gain.trackPeak
        albumPeak = gain.albumPeak
    }
}

struct Playlists: Encodable, Sendable {
    var playlist: [PlaylistItem]
    /// Cadence's own: the Mac's sidebar folders, in the Mac's order. Other
    /// clients ignore it and see the flat list the protocol describes.
    var cadenceFolder: [PlaylistFolderItem]
}

/// A sidebar folder. Its playlists are the ones whose `cadenceFolderId` is
/// its id; a folder may hold none.
struct PlaylistFolderItem: Encodable, Sendable {
    var id: String
    var name: String

    init(_ folder: PlaylistFolder) {
        id = WireID.playlistFolder(folder.id)
        name = folder.name
    }
}

struct PlaylistItem: Encodable, Sendable {
    var id: String
    var name: String
    var songCount: Int
    var duration: Int
    /// The Mac records when a playlist last changed, not when it was made, so
    /// both of the protocol's dates carry that. Left out for a playlist older
    /// than the record.
    var created: String?
    var changed: String?
    var coverArt: String?
    /// Cadence's own: the sidebar folder the playlist is filed under, left
    /// out at the top level.
    var cadenceFolderId: String?
    /// Cadence's own: the version an edit to this playlist is made against.
    var cadenceVersion: Int64
    /// Present on `getPlaylist`, absent in the list.
    var entry: [SongItem]?

    init(_ playlist: Playlist, songs: [Track]? = nil) {
        id = WireID.playlist(playlist.id)
        name = playlist.name
        // A list entry counts ids; a full playlist counts the songs it can
        // actually show, so the two agree with `entry`.
        songCount = songs?.count ?? playlist.trackIDs.count
        duration = Int((songs?.reduce(0) { $0 + $1.duration } ?? playlist.duration).rounded())
        created = playlist.updatedAt.map(Timestamp.string)
        changed = created
        coverArt = playlist.artworkID ?? songs?.compactMap(\.artworkID).first
        cadenceFolderId = playlist.folderID.map(WireID.playlistFolder)
        cadenceVersion = EditVersion.of(playlist.updatedAt)
        entry = songs?.map { SongItem($0) }
    }
}

struct Starred: Encodable, Sendable {
    var artist: [ArtistItem]
    var album: [AlbumItem]
    var song: [SongItem]
}

/// `getGenres`. The protocol's `value` is the genre's name.
struct Genres: Encodable, Sendable {
    struct Item: Encodable, Sendable {
        var value: String
        var songCount: Int
        var albumCount: Int
        /// Cadence's own: up to four covers from the genre's albums, for a
        /// tile. Other clients ignore it.
        var cadenceCoverArt: [String]

        init(_ genre: Genre) {
            value = genre.name
            songCount = genre.trackCount
            albumCount = genre.albumCount
            cadenceCoverArt = genre.artworkIDs
        }
    }
    var genre: [Item]
}

/// Cadence's own `getCadenceCatalogs` and `getCadenceCatalog`: the Mac's
/// catalogs, worked out on the Mac. Only what a reader needs: the rules
/// arrive as the one line the Mac shows, not as rules to edit.
struct Catalogs: Encodable, Sendable {
    var catalog: [CatalogItem]
}

struct CatalogItem: Encodable, Sendable {
    var id: String
    var name: String
    /// `Label is ECM and Decade is 1970s`.
    var summary: String
    var albumCount: Int
    /// Up to four covers from the catalog's albums, for a tile.
    var coverArt: [String]
    var changed: String
    /// The version an edit to this catalog is made against.
    var cadenceVersion: Int64
    /// The rules themselves, for an editor. Present on `getCadenceCatalog`,
    /// absent in the list. Clients from before edits ignore it.
    var cadenceRules: CatalogRulesItem?
    /// Present on `getCadenceCatalog`, absent in the list. In the catalog's
    /// own order.
    var album: [AlbumItem]?

    init(_ catalog: Catalog, albums: [Album], context: Catalog.Context, includingAlbums: Bool) {
        id = WireID.catalog(catalog.id)
        name = catalog.name
        summary = catalog.definition.summary(in: context)
        albumCount = albums.count
        coverArt = Catalog.covers(of: albums)
        changed = Timestamp.string(catalog.updatedAt)
        cadenceVersion = EditVersion.of(catalog.updatedAt)
        cadenceRules = includingAlbums ? CatalogRulesItem(catalog.definition) : nil
        album = includingAlbums ? albums.map { AlbumItem($0, includingSongs: false) } : nil
    }
}

/// A catalog's rules in the shape `applyCadenceEdits` takes them back: a
/// playlist rule names its playlist by wire id, `pl-…`, as everything else
/// on the wire does.
struct CatalogRulesItem: Encodable, Sendable {
    struct Rule: Encodable, Sendable {
        var field: String
        var op: String
        var text: String?
        var number: Int?
        var upperNumber: Int?
    }

    var match: String
    var sort: String
    var rules: [Rule]

    init(_ definition: Catalog.Definition) {
        match = definition.match.rawValue
        sort = definition.sort.rawValue
        rules = definition.rules.map { rule in
            var text: String? = rule.text.isEmpty ? nil : rule.text
            if rule.field == .playlist, let id = rule.playlistID { text = WireID.playlist(id) }
            return Rule(field: rule.field.rawValue, op: rule.op.rawValue, text: text,
                        number: rule.number, upperNumber: rule.upperNumber)
        }
    }
}

/// Cadence's own `getCadenceMemories`: every memory, newest first. A memory
/// is about an album, or a song on one; the song is named by its title and
/// artist, since a memory outlives the file it was written beside.
/// One album's `history.md`, as written: front matter and Markdown. The
/// client parses it; the server only passes it on.
struct AlbumHistoryItem: Encodable, Sendable {
    var albumId: String
    var text: String
    var changed: String
}

struct Memories: Encodable, Sendable {
    var memory: [MemoryItem]
}

struct MemoryItem: Encodable, Sendable {
    var id: String
    /// The album's id, the one `getAlbum` takes. It may name an album that
    /// has left the library: `getAlbum` then answers "not found".
    var albumId: String
    var album: String
    var albumArtist: String
    var year: Int?
    /// Set when the memory is about one song on the album.
    var songTitle: String?
    var songArtist: String?
    var text: String
    var created: String
    var changed: String
    var cadenceVersion: Int64

    init(_ memory: Memory) {
        let key = memory.subject.albumKey
        id = WireID.memory(memory.id)
        albumId = key.stableID
        album = key.title
        albumArtist = key.albumArtist
        year = key.year
        if case .track(let title, let artist, _) = memory.subject {
            songTitle = title
            songArtist = artist
        }
        text = memory.text
        created = Timestamp.string(memory.createdAt)
        changed = Timestamp.string(memory.updatedAt)
        cadenceVersion = EditVersion.of(memory.updatedAt)
    }
}

struct AlbumList: Encodable, Sendable {
    var album: [AlbumItem]
}

struct SearchResult: Encodable, Sendable {
    var artist: [ArtistItem]
    var album: [AlbumItem]
    var song: [SongItem]
}

// MARK: - Formats

enum Timestamp {
    /// ISO 8601 in UTC, as the protocol's `created` fields are.
    static func string(_ date: Date) -> String {
        date.formatted(.iso8601)
    }
}

enum MediaType {
    static func audio(forExtension suffix: String) -> String {
        switch suffix {
        case "flac": "audio/flac"
        case "mp3": "audio/mpeg"
        case "m4a", "m4b", "mp4", "alac": "audio/mp4"
        case "aac": "audio/aac"
        case "wav": "audio/wav"
        case "aif", "aiff": "audio/aiff"
        case "ogg", "oga": "audio/ogg"
        case "opus": "audio/opus"
        case "wv": "audio/x-wavpack"
        case "ape": "audio/x-ape"
        default: "application/octet-stream"
        }
    }
}

// MARK: - Lyrics

/// OpenSubsonic's `lyricsList`, from `getLyricsBySongId`.
struct LyricsList: Encodable, Sendable {
    var structuredLyrics: [StructuredLyrics]
}

/// One set of lyrics for a song. Cadence has at most one: the sidecar beside
/// the file.
struct StructuredLyrics: Encodable, Sendable {
    struct Line: Encodable, Sendable {
        /// Milliseconds from the start of the song. Absent in unsynced lyrics.
        var start: Int?
        var value: String
    }

    /// ISO 639 code, or `xxx` when unknown. A sidecar does not say.
    var lang = "xxx"
    var synced: Bool
    var displayArtist: String
    var displayTitle: String
    var line: [Line]

    init(_ lyrics: Lyrics, for track: Track) {
        synced = lyrics.isSynced
        displayArtist = track.artist
        displayTitle = track.title
        line = lyrics.lines.map {
            Line(start: $0.start.map { Int(($0 * 1000).rounded()) }, value: $0.text)
        }
    }
}
