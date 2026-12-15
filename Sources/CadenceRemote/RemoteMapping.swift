import Foundation
import CadenceCore

/// Where a track from the Mac's library lives, written as a `Track.url`.
///
///     cadence-remote://song/tr-0b1c…?suffix=flac
///
/// It names a song on the paired server and nothing else: no host, no key.
/// `RemoteTrackSource` turns it into a local file. Keeping the server out of
/// it means a track saved in a queue still plays after the Mac's address
/// changes.
public enum RemoteTrackLocation {
    public static let scheme = "cadence-remote"

    public static func url(songID: String, suffix: String?) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "song"
        components.path = "/" + songID
        if let suffix, !suffix.isEmpty {
            components.queryItems = [URLQueryItem(name: "suffix", value: suffix)]
        }
        // Only ids and suffixes the server issued get here, and both are
        // plain ASCII, so this does not fail for them.
        return components.url ?? URL(string: "\(scheme)://song/invalid")!
    }

    /// The song id and file extension, or nil for any URL that is not a
    /// remote track's.
    public static func parse(_ url: URL) -> (songID: String, suffix: String)? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == scheme, components.host == "song" else { return nil }
        let id = String(components.path.dropFirst())
        // Ids become file names in the cache, so only the characters the
        // server's ids are made of are accepted.
        guard isSafe(id, maximum: 80) else { return nil }
        let suffix = components.queryItems?.first { $0.name == "suffix" }?.value ?? ""
        guard suffix.isEmpty || isSafe(suffix, maximum: 8) else { return nil }
        return (id, suffix.lowercased())
    }

    private static func isSafe(_ text: String, maximum: Int) -> Bool {
        !text.isEmpty && text.utf8.count <= maximum && text.utf8.allSatisfy {
            ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 45
        }
    }
}

// MARK: - Tracks

extension Track {
    /// The song as a track the app can list, queue and play.
    ///
    /// Nil for a song whose id is not one Cadence's server issues: the id is
    /// the Mac's own track id, kept so that the same song is the same track
    /// on both devices.
    ///
    /// - Parameter albumArtist: The album's artist, when the song came with
    ///   its album. A song on its own carries the album artist's name in
    ///   `displayAlbumArtist`. A server too old to send it names only the
    ///   song's own artist, which then stands in: that puts a compilation
    ///   track under its performer until its album is loaded, and
    ///   `albumKey` is then not the album's.
    public init?(remote song: RemoteSong, albumArtist: String? = nil) {
        guard let id = RemoteIDs.uuid(song.id, prefix: "tr-") else { return nil }
        let artist = song.artist ?? ""
        self.init(
            id: id,
            url: RemoteTrackLocation.url(songID: song.id, suffix: song.suffix),
            title: song.title,
            artist: artist,
            albumArtist: albumArtist ?? song.displayAlbumArtist ?? artist,
            albumTitle: song.album ?? "",
            genre: song.genre,
            year: song.year,
            trackNumber: song.track,
            discNumber: song.discNumber,
            duration: TimeInterval(song.duration ?? 0),
            format: AudioFormat(remote: song),
            artworkID: song.coverArt,
            replayGain: song.replayGain.flatMap(ReplayGain.init(remote:)),
            dateAdded: song.created.flatMap(RemoteIDs.date) ?? .distantPast)
    }
}

extension ReplayGain {
    /// The song's gains, nil when it carries neither a track nor an album
    /// gain. A server's `baseGain` is added to each, as OpenSubsonic asks.
    public init?(remote gain: RemoteReplayGain) {
        guard gain.trackGain != nil || gain.albumGain != nil else { return nil }
        let base = gain.baseGain ?? 0
        self.init(trackGain: gain.trackGain.map { $0 + base },
                  trackPeak: gain.trackPeak,
                  albumGain: gain.albumGain.map { $0 + base },
                  albumPeak: gain.albumPeak)
    }
}

extension AudioFormat {
    /// What the song says about its file. The extension decides the codec,
    /// except for `m4a`, which holds either ALAC or AAC: a bit depth means
    /// lossless, which means ALAC.
    public init(remote song: RemoteSong) {
        let suffix = song.suffix?.lowercased() ?? ""
        let codec: Codec = switch suffix {
        case "flac": .flac
        case "mp3": .mp3
        case "wav": .wav
        case "aif", "aiff": .aiff
        case "opus": .opus
        case "ogg", "oga": .vorbis
        case "aac": .aac
        case "alac": .alac
        case "m4a", "m4b", "mp4": song.bitDepth != nil ? .alac : .aac
        case "": .other("Unknown")
        default: .other(suffix)
        }
        self.init(codec: codec, sampleRate: Double(song.samplingRate ?? 44_100),
                  bitDepth: song.bitDepth, channelCount: song.channelCount ?? 2,
                  bitRate: song.bitRate)
    }
}

// MARK: - Albums, artists, playlists

extension Album {
    /// The album with its songs, as the app's album. Songs without an id
    /// Cadence issues are left out.
    ///
    /// The album's key is built from the same name, title and year the Mac
    /// keys it by, so `stableID` here is the id the server sent.
    public init(remote album: RemoteAlbum) {
        let albumArtist = album.artist ?? ""
        self.init(
            key: Album.Key(albumArtist: albumArtist, title: album.name, year: album.year),
            tracks: (album.song ?? []).compactMap { Track(remote: $0, albumArtist: albumArtist) })
    }
}

extension SharedCatalog {
    /// A catalog from `getCadenceCatalog`, with its albums keyed as
    /// `Album(remote:)` keys them, so they are the listing's albums. Nil for
    /// an id Cadence doesn't issue.
    public init?(remote catalog: RemoteCatalog) {
        guard let id = RemoteIDs.uuid(catalog.id, prefix: "ca-") else { return nil }
        let changed = catalog.changed.flatMap(RemoteIDs.date) ?? .distantPast
        self.init(
            catalog: Catalog(id: id, name: catalog.name,
                             definition: catalog.cadenceRules.map(Catalog.Definition.init(remote:))
                                 ?? Catalog.Definition(),
                             createdAt: changed, updatedAt: changed),
            summary: catalog.summary ?? "",
            albumKeys: (catalog.album ?? []).map {
                Album.Key(albumArtist: $0.artist ?? "", title: $0.name, year: $0.year)
            })
    }
}

extension Catalog.Definition {
    /// The rules as the Mac sent them. A rule this app doesn't know, from a
    /// newer Mac, is left out; a playlist rule's `pl-` id becomes the
    /// playlist's id, as the app keeps it.
    public init(remote rules: RemoteCatalogRules) {
        self.init(
            match: Catalog.Match(rawValue: rules.match) ?? .all,
            rules: rules.rules.compactMap { rule in
                guard let field = CatalogRule.Field(rawValue: rule.field),
                      let op = CatalogRule.Operator(rawValue: rule.op) else { return nil }
                var text = rule.text ?? ""
                if field == .playlist { text = RemoteIDs.uuid(text, prefix: "pl-")?.uuidString ?? "" }
                return CatalogRule(field: field, op: op, text: text,
                                   number: rule.number, upperNumber: rule.upperNumber)
            },
            sort: CatalogSort(rawValue: rules.sort) ?? .artist)
    }
}

extension RemoteCatalogRules {
    /// The rules as `saveCatalog` takes them.
    public init(_ definition: Catalog.Definition) {
        self.init(
            match: definition.match.rawValue, sort: definition.sort.rawValue,
            rules: definition.rules.map { rule in
                var text: String? = rule.text.isEmpty ? nil : rule.text
                if rule.field == .playlist { text = rule.playlistID.map(RemoteIDs.playlist) }
                return Rule(field: rule.field.rawValue, op: rule.op.rawValue, text: text,
                            number: rule.number, upperNumber: rule.upperNumber)
            })
    }
}

extension Memory {
    /// A memory from `getCadenceMemories`. Nil for an id Cadence doesn't
    /// issue.
    public init?(remote memory: RemoteMemory) {
        guard let id = RemoteIDs.uuid(memory.id, prefix: "me-") else { return nil }
        let album = Album.Key(albumArtist: memory.albumArtist, title: memory.album, year: memory.year)
        let subject: Memory.Subject = if let title = memory.songTitle {
            .track(title: title, artist: memory.songArtist ?? "", album: album)
        } else {
            .album(album)
        }
        let created = RemoteIDs.date(memory.created) ?? .distantPast
        self.init(id: id, subject: subject, text: memory.text, createdAt: created,
                  updatedAt: RemoteIDs.date(memory.changed) ?? created)
    }
}

extension Artist {
    /// The server counts albums, not tracks or formats, so those are left
    /// empty until the artist's albums are loaded.
    public init(remote artist: RemoteArtist) {
        self.init(name: artist.name, albumCount: artist.albumCount ?? artist.album?.count ?? 0,
                  trackCount: 0, formats: [])
    }
}

extension Playlist {
    /// Nil for a playlist whose id is not one Cadence's server issues. The
    /// track ids are only there when the playlist came with its songs.
    public init?(remote playlist: RemotePlaylist) {
        guard let id = RemoteIDs.uuid(playlist.id, prefix: "pl-") else { return nil }
        let entries = playlist.entry ?? []
        self.init(
            id: id, name: playlist.name,
            trackIDs: entries.compactMap { RemoteIDs.uuid($0.id, prefix: "tr-") },
            duration: TimeInterval(playlist.duration),
            folderID: playlist.cadenceFolderId.flatMap { RemoteIDs.uuid($0, prefix: "pf-") },
            artworkID: playlist.coverArt,
            updatedAt: (playlist.changed ?? playlist.created).flatMap(RemoteIDs.date))
    }
}

extension PlaylistFolder {
    /// Nil for a folder whose id is not one Cadence's server issues.
    public init?(remote folder: RemotePlaylistFolder) {
        guard let id = RemoteIDs.uuid(folder.id, prefix: "pf-") else { return nil }
        self.init(id: id, name: folder.name)
    }
}

/// Wire ids, as the server writes them: a prefix for the kind of thing, then
/// the Mac's UUID in lowercase.
public enum RemoteIDs {
    public static func track(_ id: UUID) -> String { "tr-" + id.uuidString.lowercased() }
    public static func playlist(_ id: UUID) -> String { "pl-" + id.uuidString.lowercased() }
    public static func playlistFolder(_ id: UUID) -> String { "pf-" + id.uuidString.lowercased() }
    public static func catalog(_ id: UUID) -> String { "ca-" + id.uuidString.lowercased() }
    public static func memory(_ id: UUID) -> String { "me-" + id.uuidString.lowercased() }

    /// The UUID in an id such as `tr-0b1c…`, or nil.
    public static func uuid(_ id: String, prefix: String) -> UUID? {
        guard id.hasPrefix(prefix) else { return nil }
        return UUID(uuidString: String(id.dropFirst(prefix.count)))
    }

    static func date(_ text: String) -> Date? {
        try? Date(text, strategy: .iso8601)
    }
}
