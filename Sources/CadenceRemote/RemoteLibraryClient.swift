import Foundation
import CadenceCore

/// A paired device's connection to a Mac's library: one typed method per
/// endpoint the server offers.
///
/// Every request goes over TLS 1.3 to the paired server, whose certificate is
/// checked against the pinned fingerprint before anything is sent, and
/// carries this device's API key. A library kept on the device is read the
/// same way through a different `RemoteTransport`. Every failure is a `RemoteError`, except
/// cancellation, which is a `CancellationError`.
///
/// Changes go to the Mac in batches through `applyEdits(_:)`, and only from
/// a device the Mac allows to edit; `status()` says whether it does.
public final class RemoteLibraryClient: Sendable {

    /// The version of Cadence's protocol this client speaks. A server that
    /// reports a different one is refused with `.incompatibleServer`, so that
    /// mismatched app and server releases fail with a clear message, not a
    /// decode error halfway through a screen.
    public static let protocolVersion = 1

    /// The Subsonic API version requests say they follow.
    static let apiVersion = "1.16.1"

    public let credentials: RemoteCredentials
    /// Where browse answers are kept, when the app gives one.
    public let cache: RemoteMetadataCache?
    private let session: any RemoteTransport

    /// - Parameters:
    ///   - cache: Keeps each browse answer, so `source: .cache` can show the
    ///     library without the Mac. Search, songs and files are not cached.
    ///   - timeout: Seconds to wait for each answer. Short, so that a Mac
    ///     that is asleep is reported as unreachable promptly.
    public convenience init(credentials: RemoteCredentials, cache: RemoteMetadataCache? = nil,
                timeout: TimeInterval = 15) {
        self.init(credentials: credentials,
                  transport: PinnedSession(fingerprint: credentials.server.fingerprint, timeout: timeout),
                  cache: cache)
    }

    /// A client that sends its requests through `transport` instead of to
    /// the paired Mac. `credentials` still supply the API key each request
    /// carries; their address is only used to build the request's URL.
    public init(credentials: RemoteCredentials, transport: any RemoteTransport,
                cache: RemoteMetadataCache? = nil) {
        self.credentials = credentials
        self.cache = cache
        session = transport
    }

    deinit { session.invalidate() }

    // MARK: - Server

    /// What `connect()` learns about the server.
    public struct ServerInfo: Sendable, Equatable {
        /// The Cadence release on the Mac, for display.
        public var serverVersion: String
        public var protocolVersion: Int

        public init(serverVersion: String, protocolVersion: Int) {
            self.serverVersion = serverVersion
            self.protocolVersion = protocolVersion
        }
    }

    /// Checks that the server is the paired one, that it still accepts this
    /// device, and that it speaks this client's protocol. Call it before
    /// showing the library, and again after the network comes back.
    @discardableResult
    public func connect() async throws -> ServerInfo {
        let body = try await envelope("ping", [])
        // `envelope` refuses a different version; a missing one is refused
        // here, since ping is where the version is promised.
        guard let version = body.cadenceProtocolVersion else {
            throw RemoteError.incompatibleServer(
                serverVersion: body.serverVersion ?? "unknown", protocolVersion: nil)
        }
        return ServerInfo(serverVersion: body.serverVersion ?? "unknown", protocolVersion: version)
    }

    /// A number the Mac moves whenever songs, playlists or likes change.
    /// Compare it with the last one seen: a different value means the library
    /// should be read again. Nil from a Mac too old to report it.
    public func libraryRevision() async throws -> Int64? {
        try await status().revision
    }

    /// What one `ping` says about the library and this device.
    public struct LibraryStatus: Sendable, Equatable {
        /// See `libraryRevision()`.
        public var revision: Int64?
        /// Whether the Mac takes this device's edits. False from a Mac too
        /// old to take any.
        public var canEdit: Bool

        public init(revision: Int64?, canEdit: Bool) {
            self.revision = revision
            self.canEdit = canEdit
        }
    }

    public func status() async throws -> LibraryStatus {
        let body = try await envelope("ping", [])
        return LibraryStatus(revision: body.cadenceLibraryRevision, canEdit: body.cadenceCanEdit ?? false)
    }

    // MARK: - Browsing

    /// Every artist, grouped under index letters, in the server's order.
    public func artists(source: RemoteReadSource = .network) async throws -> [RemoteArtistIndex] {
        try await payload("getArtists", "artists", [], as: ArtistsPayload.self,
                          source: source).index ?? []
    }

    /// An artist with its albums.
    public func artist(id: String, source: RemoteReadSource = .network) async throws -> RemoteArtist {
        try await payload("getArtist", "artist", [.init(name: "id", value: id)], source: source)
    }

    /// An album with its songs, in disc and track order.
    public func album(id: String, source: RemoteReadSource = .network) async throws -> RemoteAlbum {
        try await payload("getAlbum", "album", [.init(name: "id", value: id)], source: source)
    }

    /// One page of albums. `size` is capped by the server.
    public func albums(
        _ order: RemoteAlbumOrder, size: Int = 50, offset: Int = 0,
        source: RemoteReadSource = .network
    ) async throws -> [RemoteAlbum] {
        try await payload("getAlbumList2", "albumList2", order.parameters + [
            .init(name: "size", value: String(size)),
            .init(name: "offset", value: String(offset)),
        ], as: AlbumListPayload.self, source: order == .random ? .network : source,
           cacheable: order != .random).album ?? []
    }

    public func song(id: String) async throws -> RemoteSong {
        try await payload("getSong", "song", [.init(name: "id", value: id)], cacheable: false)
    }

    /// Artists, albums and songs matching `query`. An empty query is the
    /// whole library, a page at a time.
    ///
    /// Only the empty query is cached: its pages are the library listing a
    /// client needs offline, while a real search is worth nothing stale.
    public func search(
        _ query: String, artistCount: Int = 20, albumCount: Int = 20, songCount: Int = 20,
        songOffset: Int = 0, source: RemoteReadSource = .network
    ) async throws -> RemoteSearchResult {
        try await payload("search3", "searchResult3", [
            .init(name: "query", value: query),
            .init(name: "artistCount", value: String(artistCount)),
            .init(name: "albumCount", value: String(albumCount)),
            .init(name: "songCount", value: String(songCount)),
            .init(name: "songOffset", value: String(songOffset)),
        ], source: query.isEmpty ? source : .network, cacheable: query.isEmpty)
    }

    /// Every playlist, without its songs, in the Mac's sidebar order.
    public func playlists(source: RemoteReadSource = .network) async throws -> [RemotePlaylist] {
        try await playlistList(source: source).playlists
    }

    /// Every playlist, without its songs, and the sidebar folders they are
    /// filed in. A Mac too old to share folders sends none, and the
    /// playlists then all read as top level.
    public func playlistList(source: RemoteReadSource = .network) async throws -> RemotePlaylistList {
        let answer = try await payload("getPlaylists", "playlists", [], as: PlaylistsPayload.self,
                                       source: source)
        return RemotePlaylistList(playlists: answer.playlist ?? [], folders: answer.cadenceFolder ?? [])
    }

    /// A playlist with its songs, in playlist order.
    public func playlist(id: String, source: RemoteReadSource = .network) async throws -> RemotePlaylist {
        try await payload("getPlaylist", "playlist", [.init(name: "id", value: id)], source: source)
    }

    /// The artists, albums and songs liked on the Mac.
    public func starred(source: RemoteReadSource = .network) async throws -> RemoteStarred {
        try await payload("getStarred2", "starred2", [], source: source)
    }

    /// Every genre, A–Z, with how many albums each holds. Throws
    /// `.newerServerNeeded` from a Mac too old to share genres.
    public func genres(source: RemoteReadSource = .network) async throws -> [RemoteGenre] {
        try await Self.needingNewerServer {
            try await payload("getGenres", "genres", [], as: GenresPayload.self,
                              source: source).genre ?? []
        }
    }

    /// Every catalog on the Mac, without its albums. Throws
    /// `.newerServerNeeded` from a Mac too old to share catalogs.
    public func catalogs(source: RemoteReadSource = .network) async throws -> [RemoteCatalog] {
        try await Self.needingNewerServer {
            try await payload("getCadenceCatalogs", "cadenceCatalogs", [], as: CatalogsPayload.self,
                              source: source).catalog ?? []
        }
    }

    /// A catalog with its albums, in the catalog's own order.
    public func catalog(id: String, source: RemoteReadSource = .network) async throws -> RemoteCatalog {
        try await Self.needingNewerServer {
            try await payload("getCadenceCatalog", "cadenceCatalog", [.init(name: "id", value: id)],
                              source: source)
        }
    }

    /// Every memory on the Mac, newest first. Throws `.newerServerNeeded`
    /// from a Mac too old to share memories.
    public func memories(source: RemoteReadSource = .network) async throws -> [RemoteMemory] {
        try await Self.needingNewerServer {
            try await payload("getCadenceMemories", "cadenceMemories", [], as: MemoriesPayload.self,
                              source: source).memory ?? []
        }
    }

    /// The lyrics kept beside the song's file, or nil for a song without any.
    /// Throws `.newerServerNeeded` from a Mac too old to share lyrics. Not
    /// cached: a song's words are read as it plays.
    public func lyrics(songID: String) async throws -> RemoteLyrics? {
        try await Self.needingNewerServer {
            try await payload("getLyricsBySongId", "lyricsList", [.init(name: "id", value: songID)],
                              as: LyricsListPayload.self, cacheable: false).structuredLyrics?.first
        }
    }

    /// The history kept in the album's folder, or nil for an album without
    /// one. Throws `.newerServerNeeded` from a Mac too old to share
    /// histories.
    public func albumHistory(id: String, source: RemoteReadSource = .network) async throws -> RemoteAlbumHistory? {
        do {
            return try await Self.needingNewerServer {
                try await payload("getCadenceAlbumHistory", "cadenceAlbumHistory",
                                  [.init(name: "id", value: id)], source: source)
            }
        } catch RemoteError.notFound {
            return nil
        }
    }

    // MARK: - Edits

    /// Sends edits to the Mac, at most 100, and returns its answer to each,
    /// in order. Throws `.editsNotAllowed` when the Mac doesn't take this
    /// device's edits, `.newerServerNeeded` from a Mac too old to take any,
    /// and the usual errors when the Mac can't be asked. An edit the Mac
    /// answered is kept there under its id, so sending it again after a
    /// failure changes nothing twice.
    public func applyEdits(_ edits: [RemoteEdit]) async throws -> [RemoteEditAnswer] {
        var request = try request("applyCadenceEdits", [])
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(EditBatch(edits: edits))
        do {
            let (data, response) = try await session.data(for: request)
            _ = try Self.checked(response, data)
            return try Self.decode(EditAnswersPayload.self, "cadenceEdits", data).edit ?? []
        } catch RemoteError.server(code: 50, _) {
            throw RemoteError.editsNotAllowed
        } catch {
            throw Self.olderServerMapped(error)
        }
    }

    private struct EditBatch: Encodable { var edits: [RemoteEdit] }

    /// A Mac from before genres and catalogs were shared answers "Unknown
    /// endpoint", which is the protocol's generic error and says nothing
    /// the listener can act on.
    private static func needingNewerServer<Value>(_ read: () async throws -> Value) async throws -> Value {
        do {
            return try await read()
        } catch {
            throw olderServerMapped(error)
        }
    }

    static func olderServerMapped(_ error: any Error) -> any Error {
        if case RemoteError.server(code: 0, "Unknown endpoint.") = error {
            return RemoteError.newerServerNeeded
        }
        return error
    }

    // MARK: - Files

    /// The song's original file, saved at `destination`. Replaces anything
    /// already there, and leaves nothing there when it fails.
    public func download(songID: String, to destination: URL) async throws {
        let request = try request("download", [.init(name: "id", value: songID)])
        let (file, response) = try await session.download(for: request)
        defer { try? FileManager.default.removeItem(at: file) }
        guard response.statusCode == 200, !Self.isJSON(response) else {
            // Errors are envelopes, small enough to read from the file.
            throw Self.failure(response, body: (try? Data(contentsOf: file)) ?? Data())
        }
        let manager = FileManager.default
        try? manager.createDirectory(at: destination.deletingLastPathComponent(),
                                     withIntermediateDirectories: true)
        _ = try? manager.removeItem(at: destination)
        do {
            try manager.moveItem(at: file, to: destination)
        } catch {
            throw RemoteError.invalidResponse
        }
    }

    // MARK: - Background downloads

    /// Short-lived permission to download one song without the API key, for
    /// a request handed to the system to carry out in the background. The
    /// system keeps that request outside the app, so the key must not be in
    /// it. Throws `.notFound` for an unknown song, and `.server` from a Mac
    /// too old to issue tokens.
    public func downloadToken(songID: String) async throws -> RemoteDownloadToken {
        try await payload("getDownloadToken", "downloadToken", [.init(name: "id", value: songID)],
                          cacheable: false)
    }

    // MARK: - Pairing another device

    /// What the Mac says about a claim it accepted.
    public struct DeviceClaimReceipt: Decodable, Sendable, Equatable {
        /// The claim's id on the wire; the new device uses the same one.
        public var claim: String
        /// ISO 8601: when the Mac stops holding the claim.
        public var expires: String
    }

    /// Vouches for a device that is showing `claim` as a QR code, such as an
    /// Apple TV: the Mac holds the claim for a few minutes, and the device
    /// can then trade it for its own key (`RemoteDeviceClaim`). Throws
    /// `.newerServerNeeded` from a Mac too old to pair devices this way, and
    /// `.server` when the Mac will not take another claim now.
    @discardableResult
    public func authorize(_ claim: DeviceClaim) async throws -> DeviceClaimReceipt {
        try await Self.needingNewerServer {
            try await payload("getCadenceDeviceClaim", "cadenceDeviceClaim",
                              [.init(name: "secret", value: claim.secret),
                               .init(name: "name", value: claim.name)],
                              cacheable: false)
        }
    }

    /// A `download` request signed with a download token instead of the API
    /// key. Nothing else in it is secret.
    public func downloadRequest(songID: String, token: String) throws -> URLRequest {
        try request("download", [.init(name: "id", value: songID), .init(name: "token", value: token)],
                    withKey: false)
    }

    /// Cover art, as image bytes. With `size`, a thumbnail at least that
    /// many pixels on its long side; without, the full image.
    public func coverArt(id: String, size: Int? = nil) async throws -> Data {
        var parameters = [URLQueryItem(name: "id", value: id)]
        if let size { parameters.append(.init(name: "size", value: String(size))) }
        let (data, response) = try await session.data(for: try request("getCoverArt", parameters))
        guard response.statusCode == 200, !Self.isJSON(response) else {
            throw Self.failure(response, body: data)
        }
        return data
    }

    // MARK: - Requests

    private func request(_ endpoint: String, _ parameters: [URLQueryItem],
                         withKey: Bool = true) throws -> URLRequest {
        guard let base = credentials.server.baseURL,
              var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
        else { throw RemoteError.invalidResponse }
        components.path = "/rest/\(endpoint)"
        let key: [URLQueryItem] = withKey ? [.init(name: "apiKey", value: credentials.apiKey)] : []
        components.queryItems = parameters + key + [
            .init(name: "f", value: "json"),
            .init(name: "c", value: "Cadence"),
            .init(name: "v", value: Self.apiVersion),
        ]
        // `URLComponents` leaves `+` alone in a query, where a server reads
        // it as a space. Keys and searches can contain one.
        components.percentEncodedQuery = components.percentEncodedQuery?
            .replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { throw RemoteError.invalidResponse }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private func envelope(_ endpoint: String, _ parameters: [URLQueryItem]) async throws -> Envelope.Body {
        let (data, response) = try await session.data(for: try request(endpoint, parameters))
        return try Self.checked(response, data)
    }

    private func payload<Value: Decodable>(
        _ endpoint: String, _ key: String, _ parameters: [URLQueryItem],
        as type: Value.Type = Value.self, source: RemoteReadSource = .network,
        cacheable: Bool = true
    ) async throws -> Value {
        let data: Data
        switch source {
        case .cache:
            guard cacheable, let cached = cache?.data(for: endpoint, parameters) else {
                throw RemoteError.notCached
            }
            data = cached
        case .network:
            let (fetched, response) = try await session.data(for: try request(endpoint, parameters))
            _ = try Self.checked(response, fetched)
            data = fetched
        }
        let value = try Self.decode(Value.self, key, data)
        // Kept only once it has decoded, so the cache never holds an answer
        // this client cannot read.
        if source == .network, cacheable { cache?.store(data, for: endpoint, parameters) }
        return value
    }

    private static func decode<Value: Decodable>(_ type: Value.Type, _ key: String, _ data: Data) throws -> Value {
        let decoder = JSONDecoder()
        decoder.userInfo[Payload<Value>.keyInfo] = key
        do {
            return try decoder.decode(Payload<Value>.self, from: data).value
        } catch {
            throw RemoteError.invalidResponse
        }
    }

    /// The envelope of a successful answer, or the error the answer stands
    /// for.
    static func checked(_ response: HTTPURLResponse, _ data: Data) throws -> Envelope.Body {
        guard response.statusCode == 200 else { throw failure(response, body: data) }
        guard let body = try? JSONDecoder().decode(Envelope.self, from: data).body else {
            throw RemoteError.invalidResponse
        }
        try checkVersion(body)
        if let error = body.error { throw mapped(error) }
        guard body.status == "ok" else { throw RemoteError.invalidResponse }
        return body
    }

    /// The error for an answer that is not a success: a status, or an
    /// envelope with the protocol's error in it.
    static func failure(_ response: HTTPURLResponse, body data: Data) -> RemoteError {
        if response.statusCode == 429 {
            let seconds = response.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
            return .busy(retryAfter: seconds ?? 1)
        }
        if let body = try? JSONDecoder().decode(Envelope.self, from: data).body {
            if let mismatch = versionMismatch(body) { return mismatch }
            if let error = body.error { return mapped(error) }
        }
        return .invalidResponse
    }

    /// Checked on every answer, not only at `connect()`: a Mac updated while
    /// the app was open is caught on the next request.
    private static func checkVersion(_ body: Envelope.Body) throws {
        if let mismatch = versionMismatch(body) { throw mismatch }
    }

    private static func versionMismatch(_ body: Envelope.Body) -> RemoteError? {
        guard let version = body.cadenceProtocolVersion, version != protocolVersion else { return nil }
        return .incompatibleServer(serverVersion: body.serverVersion ?? "unknown",
                                   protocolVersion: version)
    }

    private static func mapped(_ error: Envelope.Failure) -> RemoteError {
        switch error.code {
        // No key, a wrong one, or a mechanism this server refuses: in every
        // case this device's way in is gone, and pairing again is the fix.
        case 40, 41, 42, 43, 44: .notPaired
        case 70: .notFound
        default: .server(code: error.code, message: error.message ?? "")
        }
    }

    private static func isJSON(_ response: HTTPURLResponse) -> Bool {
        response.value(forHTTPHeaderField: "Content-Type")?
            .lowercased().hasPrefix("application/json") ?? false
    }
}
