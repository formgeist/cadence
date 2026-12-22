import Foundation
import CadenceLibrary

/// The read-only library server: takes a parsed request, returns a response.
///
/// It knows nothing about sockets. `HTTPListener` feeds it requests in the
/// app; tests call `respond(to:)` directly. That split is what lets every
/// endpoint be tested without opening a port.
///
/// **One narrow write path.** Everything under `/rest/` is reached with `GET`
/// or `HEAD` only, and changes nothing, except `applyCadenceEdits`: `POST`
/// only, JSON only, and only for a device the user has allowed to edit. It
/// changes playlists, folders, likes, memories and catalogs, through
/// `LibraryEditor`, and nothing else; the Subsonic write endpoints are not
/// routed at all. The other requests that change something are `POST /pair`
/// and `POST /pair/claim/redeem`, which can add a paired device and nothing
/// else.
public struct LibraryServer: Sendable {

    public struct Configuration: Sendable {
        /// Reported to clients in every response, so a client can tell which
        /// release it is talking to.
        public var serverVersion: String
        /// Failed attempts from one address, within `failureWindow` seconds,
        /// before that address is refused for `blockDuration` seconds. A
        /// failed attempt is a request with a missing or wrong key, or a
        /// pairing request that was refused.
        public var failureLimit = 10
        public var failureWindow: TimeInterval = 60
        public var blockDuration: TimeInterval = 60
        /// Files one device may be sent at the same time.
        public var streamsPerDevice = 4
        /// How long a download token works. See `DownloadTokens`.
        public var downloadTokenLifetime: TimeInterval = 6 * 60 * 60
        public var now: @Sendable () -> Date = Date.init

        public init(serverVersion: String) {
            self.serverVersion = serverVersion
        }
    }

    private let configuration: Configuration
    private let authenticator: any Authenticator
    private let endpoints: LibraryEndpoints
    private let pairing: PairingSession?
    private let claims: DeviceClaims?
    private let throttle: FailureThrottle
    private let tokens: DownloadTokens
    private let editor: LibraryEditor
    let streams: StreamLimiter

    /// The server writes `library` only through `LibraryEditor`, for a device
    /// allowed to edit. `onChange` hears about each batch of edits that
    /// changed something, with the device that sent it, so the Mac's window
    /// can re-read what changed.
    public init(configuration: Configuration, authenticator: any Authenticator,
                library: SQLiteLibraryStore, artwork: DiskArtworkStore? = nil,
                pairing: PairingSession? = nil, claims: DeviceClaims? = nil,
                onChange: (@Sendable (LibraryChange, PairedDevice.ID) async -> Void)? = nil) {
        self.configuration = configuration
        self.authenticator = authenticator
        self.pairing = pairing
        self.claims = claims
        endpoints = LibraryEndpoints(library: library, artwork: artwork)
        editor = LibraryEditor(library: library, now: configuration.now, onChange: onChange)
        throttle = FailureThrottle(
            limit: configuration.failureLimit, window: configuration.failureWindow,
            block: configuration.blockDuration, now: configuration.now)
        streams = StreamLimiter(limit: configuration.streamsPerDevice)
        tokens = DownloadTokens(lifetime: configuration.downloadTokenLifetime)
    }

    /// The listener's limits: the default ones, except that a batch of edits
    /// may carry more than the 1 KB a pairing request needs.
    public static var listenerLimits: HTTPListener.Limits {
        var limits = HTTPListener.Limits()
        limits.parser.bodyBytesByPath[editsPath] = 256 * 1024
        return limits
    }

    static let editsPath = "/rest/applyCadenceEdits"

    // MARK: - Routing

    private enum Endpoint: String, CaseIterable {
        case ping
        case getOpenSubsonicExtensions
        case getMusicFolders
        case getArtists
        case getArtist
        case getAlbum
        case getAlbumList2
        case getSong
        /// OpenSubsonic's `songLyrics`: the `.lrc` or `.txt` beside a song.
        case getLyricsBySongId
        case search3
        case stream
        case download
        case getCoverArt
        case getPlaylists
        case getPlaylist
        case getStarred2
        case getGenres
        /// Cadence's own: the Mac's catalogs, worked out on the Mac.
        case getCadenceCatalogs
        case getCadenceCatalog
        /// Cadence's own: every memory, for a device to show and edit.
        case getCadenceMemories
        /// Cadence's own: the `history.md` kept in one album's folder.
        case getCadenceAlbumHistory
        /// Cadence's own, and the one write: a batch of edits from a device
        /// allowed to make them. See `LibraryEditor`.
        case applyCadenceEdits
        /// Cadence's own: a short-lived token for downloading one song in the
        /// background, so the API key stays out of the system's copy of the
        /// request. See `DownloadTokens`.
        case getDownloadToken
        /// Cadence's own: a paired device vouches for a new one, such as an
        /// Apple TV, that is showing a QR code. See `DeviceClaims`.
        case getCadenceDeviceClaim

        /// The one endpoint a client may call before it has a key: it is how
        /// a client learns which ways of signing in the server offers.
        var isPublic: Bool { self == .getOpenSubsonicExtensions }
    }

    public func respond(to request: HTTPRequest) async -> HTTPResponse {
        // An address serving a block is refused before anything else is
        // looked at, a correct key included.
        if let address = request.remoteAddress,
           let seconds = throttle.secondsBlocked(address) {
            return Self.tooManyRequests(retryAfter: seconds)
        }

        if request.path == "/pair" { return await pair(request) }
        if request.path == Self.claimProofPath { return await claimProof(request) }
        if request.path == Self.claimRedeemPath { return await claimRedeem(request) }
        // Edits are `POST` to their own path, exactly. Everything else is the
        // library, which is read with `GET` and `HEAD` and nothing more.
        if request.path == Self.editsPath {
            guard request.method == .post else { return .empty(.methodNotAllowed) }
            guard Self.isJSON(request) else { return .empty(.unsupportedMediaType) }
        } else if request.method == .post {
            return .empty(.methodNotAllowed)
        }

        // `/rest/<name>`, or `/rest/<name>.view` as older clients spell it.
        // An exact match against the table: the path is never interpreted.
        guard request.path.hasPrefix("/rest/") else { return .empty(.notFound) }
        var name = String(request.path.dropFirst("/rest/".count))
        if name.hasSuffix(".view") { name.removeLast(".view".count) }
        guard let endpoint = Endpoint(rawValue: name),
              endpoint != .getCadenceDeviceClaim || claims != nil else {
            return failure(.generic, "Unknown endpoint.", status: .notFound)
        }
        // Reached here only as `/rest/applyCadenceEdits.view`, by `GET`.
        if endpoint == .applyCadenceEdits, request.method != .post { return .empty(.methodNotAllowed) }

        var device: PairedDevice.ID?
        if !endpoint.isPublic {
            switch await authenticate(request, endpoint) {
            case .device(let id):
                device = id
            case .refused(let refusal):
                noteFailure(request)
                return refusal
            }
        }

        do {
            switch endpoint {
            case .ping:
                // Cadence's own additions: the library's revision, so a
                // paired device can tell with one cheap request whether
                // anything it shows has changed, and whether this Mac takes
                // its edits, so it shows edit controls only when they work.
                // Other clients ignore both.
                let revision = try await endpoints.library.libraryRevision()
                var canEdit = false
                if let device { canEdit = await authenticator.mayEdit(device) }
                return SubsonicResponse.ok([("cadenceLibraryRevision", revision),
                                            ("cadenceCanEdit", canEdit)],
                                           serverVersion: configuration.serverVersion).httpResponse()
            case .getOpenSubsonicExtensions:
                var extensions = [Extension(name: "apiKeyAuthentication", versions: [1]),
                           Extension(name: "cadenceDownloadTokens", versions: [1]),
                           Extension(name: "cadenceCatalogs", versions: [1]),
                           Extension(name: "cadenceMemories", versions: [1]),
                           Extension(name: "cadenceAlbumHistory", versions: [1]),
                           Extension(name: "cadenceEdits", versions: [1]),
                           Extension(name: "songLyrics", versions: [1])]
                if claims != nil { extensions.append(Extension(name: "cadenceDeviceClaims", versions: [1])) }
                return ok("openSubsonicExtensions", extensions)
            case .getMusicFolders:
                return ok("musicFolders", endpoints.musicFolders())
            case .getArtists:
                return ok("artists", try await endpoints.artists())
            case .getArtist:
                return ok("artist", try await endpoints.artist(request))
            case .getAlbum:
                return ok("album", try await endpoints.album(request))
            case .getAlbumList2:
                return ok("albumList2", try await endpoints.albumList(request))
            case .getSong:
                return ok("song", try await endpoints.song(request))
            case .getLyricsBySongId:
                return ok("lyricsList", try await endpoints.lyrics(request))
            case .search3:
                return ok("searchResult3", try await endpoints.search(request))
            case .getPlaylists:
                return ok("playlists", try await endpoints.playlists())
            case .getPlaylist:
                return ok("playlist", try await endpoints.playlist(request))
            case .getStarred2:
                return ok("starred2", try await endpoints.starred())
            case .getGenres:
                return ok("genres", try await endpoints.genres())
            case .getCadenceCatalogs:
                return ok("cadenceCatalogs", try await endpoints.catalogs(now: configuration.now()))
            case .getCadenceCatalog:
                return ok("cadenceCatalog", try await endpoints.catalog(request, now: configuration.now()))
            case .getCadenceMemories:
                return ok("cadenceMemories", try await endpoints.memories())
            case .getCadenceAlbumHistory:
                return ok("cadenceAlbumHistory", try await endpoints.albumHistory(request))
            case .applyCadenceEdits:
                guard let device, await authenticator.mayEdit(device) else {
                    return failure(.notAuthorized, "This Mac doesn't allow edits from this device.")
                }
                do {
                    return ok("cadenceEdits", try await editor.apply(request.body, device: device))
                } catch let refusal as EndpointFailure {
                    return failure(refusal.code, refusal.message)
                } catch {
                    // The edits answered before the failure are kept, and
                    // the device sends the rest again later.
                    return failure(.generic, "The library could not be changed.")
                }
            case .getCadenceDeviceClaim:
                guard let claims, let secret = request.parameter("secret") else {
                    throw EndpointFailure.missing("secret")
                }
                guard let name = request.parameter("name"), !name.isEmpty else {
                    throw EndpointFailure.missing("name")
                }
                var voucher = "A paired device"
                if let device, let known = await authenticator.name(of: device) { voucher = known }
                guard let authorized = await claims.authorize(
                    secret: secret, name: name, voucher: voucher) else {
                    // Not a secret, or too many devices waiting for a key.
                    noteFailure(request)
                    return failure(.missingParameter, "This device claim cannot be accepted now.")
                }
                return ok("cadenceDeviceClaim", DeviceClaimAnswer(
                    claim: authorized.claim,
                    expires: authorized.expiresAt.formatted(.iso8601)))
            case .getDownloadToken:
                // Only for a song that exists, so a token is never issued for
                // an id nothing answers to.
                let song = try await endpoints.song(request)
                guard let device else { return failure(.invalidAPIKey, "Invalid API key.") }
                let issued = tokens.issue(songID: song.id, device: device, now: configuration.now())
                return ok("downloadToken", DownloadToken(
                    token: issued.token,
                    expires: issued.expires.formatted(.iso8601)))
            // These answer with the bytes themselves. A failure is still an
            // envelope, which a client tells apart by its content type.
            case .stream, .download:
                var response = try await endpoints.audio(request)
                // Only a response that will send a file holds a place. An
                // error, or a range that cannot be satisfied, sends none.
                guard response.file != nil, let device else { return response }
                guard streams.acquire(device) else {
                    return Self.tooManyRequests(retryAfter: 1)
                }
                let streams = streams
                response.onFinish = { streams.release(device) }
                return response
            case .getCoverArt:
                return try await endpoints.coverArt(request)
            }
        } catch let refusal as EndpointFailure {
            return failure(refusal.code, refusal.message)
        } catch {
            // Whatever the store said stays here. An error's description can
            // hold a path or a query, and a client is owed neither.
            return failure(.generic, "The library could not be read.")
        }
    }

    private func ok(_ key: String, _ value: some Encodable & Sendable) -> HTTPResponse {
        SubsonicResponse.ok(key, value, serverVersion: configuration.serverVersion).httpResponse()
    }

    // MARK: - Pairing

    /// Exactly one of `token` (from the QR code) and `code` (typed).
    private struct PairingRequest: Decodable {
        var token: String?
        var code: String?
        var name: String
    }

    private struct PairingResponse: Encodable {
        var apiKey: String
        var deviceId: String
        var serverVersion: String
        var cadenceProtocolVersion: Int
    }

    /// `POST /pair` — the one request that changes anything, and the one a
    /// device can make without a key, since getting a key is its purpose.
    ///
    /// It is not part of the library API and sits outside `/rest/` to say so.
    /// It can add a paired device and do nothing else. It only works while
    /// the user has a pairing code on screen; `PairingSession` holds the
    /// rules that make a six-digit code safe to accept.
    private func pair(_ request: HTTPRequest) async -> HTTPResponse {
        guard let pairing else { return .empty(.notFound) }
        guard request.method == .post else { return .empty(.methodNotAllowed) }
        // Exactly JSON. A browser cannot send this content type across
        // origins without asking first, which keeps a web page the user
        // happens to have open from making this request for them.
        guard Self.isJSON(request) else { return .empty(.unsupportedMediaType) }
        guard let body = try? JSONDecoder().decode(PairingRequest.self, from: request.body) else {
            return .empty(.badRequest)
        }

        let paired: (device: PairedDevice, apiKey: String)?
        switch (body.token, body.code) {
        case (let token?, nil):
            paired = await pairing.redeem(token: token, deviceName: body.name)
        case (nil, let code?):
            paired = await pairing.redeem(code: code, deviceName: body.name)
        default:
            return .empty(.badRequest)
        }
        guard let paired else {
            noteFailure(request)
            // One answer for wrong, expired, used up and not open.
            return Self.json(.forbidden, ["error": "pairing_failed"])
        }
        return Self.json(.ok, PairingResponse(
            apiKey: paired.apiKey,
            deviceId: paired.device.id.uuidString.lowercased(),
            serverVersion: configuration.serverVersion,
            cadenceProtocolVersion: SubsonicResponse.cadenceProtocolVersion))
    }

    // MARK: - Claiming a device

    static let claimProofPath = "/pair/claim/proof"
    static let claimRedeemPath = "/pair/claim/redeem"

    private struct ClaimProofRequest: Decodable {
        var claim: String
        var nonce: String
    }

    private struct ClaimRedeemRequest: Decodable {
        var claim: String
        var nonce: String
        var confirmation: String
    }

    /// `POST /pair/claim/proof`: shows a device that holds a claim's secret
    /// that this is the Mac the claim was made for. Sends no key, and spends
    /// nothing. Without a key, like `/pair`.
    private func claimProof(_ request: HTTPRequest) async -> HTTPResponse {
        guard let claims else { return .empty(.notFound) }
        guard request.method == .post else { return .empty(.methodNotAllowed) }
        guard Self.isJSON(request) else { return .empty(.unsupportedMediaType) }
        guard let body = try? JSONDecoder().decode(ClaimProofRequest.self, from: request.body) else {
            return .empty(.badRequest)
        }
        switch await claims.proof(claim: body.claim, nonce: body.nonce) {
        case .proof(let proof):
            return Self.json(.ok, ["proof": proof])
        case .awaitingApproval:
            // Not a failure: the device is told to wait, and asks again.
            return Self.json(.accepted, ["status": "awaiting_approval"])
        case .refused:
            noteFailure(request)
            return Self.json(.forbidden, ["error": "pairing_failed"])
        }
    }

    /// `POST /pair/claim/redeem`: trades a claim for a key, for a device that
    /// has checked the proof. The answer is the one `POST /pair` gives.
    private func claimRedeem(_ request: HTTPRequest) async -> HTTPResponse {
        guard let claims else { return .empty(.notFound) }
        guard request.method == .post else { return .empty(.methodNotAllowed) }
        guard Self.isJSON(request) else { return .empty(.unsupportedMediaType) }
        guard let body = try? JSONDecoder().decode(ClaimRedeemRequest.self, from: request.body) else {
            return .empty(.badRequest)
        }
        guard let paired = await claims.redeem(
            claim: body.claim, nonce: body.nonce, confirmation: body.confirmation) else {
            noteFailure(request)
            return Self.json(.forbidden, ["error": "pairing_failed"])
        }
        return Self.json(.ok, PairingResponse(
            apiKey: paired.apiKey,
            deviceId: paired.device.id.uuidString.lowercased(),
            serverVersion: configuration.serverVersion,
            cadenceProtocolVersion: SubsonicResponse.cadenceProtocolVersion))
    }

    private static func isJSON(_ request: HTTPRequest) -> Bool {
        let contentType = request.headers["content-type"]?
            .split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased()
        return contentType == "application/json"
    }

    private static func json(_ status: HTTPStatus, _ value: some Encodable) -> HTTPResponse {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return HTTPResponse(status: status, contentType: "application/json; charset=utf-8",
                            body: (try? encoder.encode(value)) ?? Data("{}".utf8))
    }

    // MARK: - Authentication

    /// Nil when the request carries a valid API key; otherwise the refusal.
    ///
    /// API keys are the only way in. A user name, password or token is
    /// refused as a mechanism, not checked, so there is no password for
    /// anyone to guess. A missing key and a wrong key get the same answer.
    private enum Authentication {
        case device(PairedDevice.ID)
        case refused(HTTPResponse)
    }

    private func authenticate(_ request: HTTPRequest, _ endpoint: Endpoint) async -> Authentication {
        let legacy = ["u", "p", "t", "s"].contains { request.parameter($0) != nil }
        // A download token, in place of the key, on `download` alone.
        if endpoint == .download, !legacy, request.parameter("apiKey") == nil,
           let token = request.parameter("token") {
            guard let songID = request.parameter("id"),
                  let device = tokens.verify(token, songID: songID, now: configuration.now()),
                  await authenticator.isPaired(device)
            else {
                return .refused(failure(.notAuthorized, "This download token is not valid. Ask for a new one."))
            }
            return .device(device)
        }
        guard let key = request.parameter("apiKey") else {
            return .refused(legacy
                ? failure(.authenticationMechanismNotSupported,
                          "This server accepts API keys only.")
                : failure(.invalidAPIKey, "Invalid API key."))
        }
        guard !legacy else {
            return .refused(failure(.conflictingAuthentication,
                                    "Send an API key alone, without a user name."))
        }
        guard let device = await authenticator.device(forAPIKey: key) else {
            return .refused(failure(.invalidAPIKey, "Invalid API key."))
        }
        return .device(device)
    }

    // MARK: - Limits

    private func noteFailure(_ request: HTTPRequest) {
        if let address = request.remoteAddress { throttle.recordFailure(address) }
    }

    /// 429 with `Retry-After`, in whole seconds, rounded up so a client that
    /// waits exactly that long is not refused again.
    private static func tooManyRequests(retryAfter seconds: TimeInterval) -> HTTPResponse {
        HTTPResponse(
            status: .tooManyRequests,
            headers: [(name: "Retry-After", value: String(max(1, Int(seconds.rounded(.up)))))])
    }

    private func failure(
        _ code: SubsonicResponse.ErrorCode, _ message: String, status: HTTPStatus = .ok
    ) -> HTTPResponse {
        SubsonicResponse.failed(.init(code, message), serverVersion: configuration.serverVersion)
            .httpResponse(status: status)
    }

    private struct DownloadToken: Encodable, Sendable {
        var token: String
        /// ISO 8601.
        var expires: String
    }

    private struct DeviceClaimAnswer: Encodable, Sendable {
        var claim: String
        /// ISO 8601.
        var expires: String
    }

    private struct Extension: Encodable, Sendable {
        var name: String
        var versions: [Int]
    }
}
