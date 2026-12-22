import Foundation
import CadenceCore
import Security

/// Pairs a device that cannot scan the Mac's QR code, such as an Apple TV,
/// using a device that is already paired.
///
/// The TV shows a `DeviceClaim` as a QR code. A paired device scans it and
/// calls `RemoteLibraryClient.authorize(_:)`. This type is the TV's half,
/// run once the Mac is found (by Bonjour, at `host` and `port`). The TV has
/// no fingerprint to check the Mac against, so the order is what makes it
/// safe:
///
/// 1. Connect, accepting any certificate and noting its fingerprint, and send
///    the claim's id and a fresh nonce. Nothing secret goes in this request:
///    the id is a hash of the secret.
/// 2. The Mac answers with an HMAC, keyed by the secret, over the nonce and
///    the fingerprint of the certificate *it* is using. Check it against the
///    fingerprint noted in step 1. Something answering in the Mac's place
///    does not know the secret, and something relaying to the real Mac shows
///    a different certificate, so both fail here, before the TV sends
///    anything it could use.
/// 3. Pin that fingerprint, and send the TV's own HMAC to trade the claim
///    for a key.
///
/// The Mac asks its user before it lets a claimed device in, so step 1 may
/// be answered "awaiting approval" (202) for a while. `pair` asks again every
/// couple of seconds until the user answers or `approvalTimeout` passes.
public enum RemoteDeviceClaim {

    /// - Parameters:
    ///   - serverName: The Mac's name as found, to show; kept in the
    ///     credentials.
    /// - Throws: `RemoteError`: `.untrustedServer` when the answering server
    ///   cannot prove it holds the secret, `.pairingRefused` for a claim the
    ///   Mac does not hold (unknown, expired, used, or never authorized),
    ///   `.newerServerNeeded` from a Mac without device claims.
    public static func pair(
        _ claim: DeviceClaim, host: String, port: UInt16, serverName: String,
        timeout: TimeInterval = 15, approvalTimeout: TimeInterval = 90,
        pollInterval: Duration = .seconds(2),
        awaitingApproval: (@Sendable () -> Void)? = nil
    ) async throws -> RemoteCredentials {
        let id = DeviceClaimProof.claimID(secret: claim.secret)
        let nonce = DeviceClaimProof.makeNonce()
        var server = RemoteServer(host: host, port: port, fingerprint: "", name: serverName)
        guard let base = server.baseURL else { throw RemoteError.invalidResponse }

        // 1 and 2.
        let observer = ObservingSession(timeout: timeout)
        defer { observer.invalidate() }
        let waitUntil = Date().addingTimeInterval(approvalTimeout)
        let proofReply: Data
        var told = false
        while true {
            let (data, status) = try await post(
                to: base.appending(path: "pair/claim/proof"),
                ["claim": id, "nonce": nonce], using: observer.data(for:))
            guard status == 202 else { proofReply = data; break }
            // Still being asked on the Mac. A user who does not answer in
            // time is the same as one who says no.
            guard Date() < waitUntil else { throw RemoteError.pairingRefused }
            if !told { told = true; awaitingApproval?() }
            try await Task.sleep(for: pollInterval)
        }
        guard let fingerprint = observer.fingerprint else { throw RemoteError.untrustedServer }
        guard let proof = try? JSONDecoder().decode(Proof.self, from: proofReply).proof,
              DeviceClaimProof.isValidServerProof(
                proof, secret: claim.secret, nonce: nonce, fingerprint: fingerprint)
        else { throw RemoteError.untrustedServer }

        // 3.
        server.fingerprint = fingerprint
        let pinned = PinnedSession(fingerprint: fingerprint, timeout: timeout)
        defer { pinned.invalidate() }
        let confirmation = DeviceClaimProof.deviceConfirmation(
            secret: claim.secret, nonce: nonce, fingerprint: fingerprint)
        let (reply, _) = try await post(
            to: base.appending(path: "pair/claim/redeem"),
            ["claim": id, "nonce": nonce, "confirmation": confirmation], using: pinned.data(for:))
        guard let paired = try? JSONDecoder().decode(RemotePairing.Response.self, from: reply),
              !paired.apiKey.isEmpty
        else { throw RemoteError.invalidResponse }
        guard paired.cadenceProtocolVersion == RemoteLibraryClient.protocolVersion else {
            throw RemoteError.incompatibleServer(serverVersion: paired.serverVersion,
                                                 protocolVersion: paired.cadenceProtocolVersion)
        }
        return RemoteCredentials(server: server, apiKey: paired.apiKey, deviceID: paired.deviceId)
    }

    private struct Proof: Decodable { var proof: String }

    private static func post(
        to url: URL, _ body: [String: String],
        using perform: (URLRequest) async throws -> (Data, HTTPURLResponse)
    ) async throws -> (Data, status: Int) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await perform(request)
        switch response.statusCode {
        case 200, 202: return (data, response.statusCode)
        case 403: throw RemoteError.pairingRefused
        // A Mac from before device claims does not route the path at all.
        case 404: throw RemoteError.newerServerNeeded
        default: throw RemoteLibraryClient.failure(response, body: data)
        }
    }
}

/// A `URLSession` that accepts any certificate and keeps the fingerprint of
/// the one it was shown. For the one request that carries nothing secret;
/// `RemoteDeviceClaim` decides afterwards whether the certificate is the
/// Mac's.
private final class ObservingSession: @unchecked Sendable {
    private let session: URLSession
    private let lock = NSLock()
    private var observed: String?

    init(timeout: TimeInterval) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = timeout
        configuration.waitsForConnectivity = false
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv13
        session = URLSession(configuration: configuration)
    }

    var fingerprint: String? { lock.withLock { observed } }

    func invalidate() { session.invalidateAndCancel() }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let delegate = Observer { [self] fingerprint in lock.withLock { observed = fingerprint } }
        do {
            let (data, response) = try await session.data(for: request, delegate: delegate)
            guard let http = response as? HTTPURLResponse else { throw RemoteError.invalidResponse }
            return (data, http)
        } catch let error as RemoteError {
            throw error
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw RemoteError.transport(error)
        } catch {
            throw RemoteError.unreachable
        }
    }

    private final class Observer: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let note: @Sendable (String) -> Void
        init(_ note: @escaping @Sendable (String) -> Void) { self.note = note }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) {
            guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
                  let trust = challenge.protectionSpace.serverTrust,
                  let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
                  let leaf = chain.first
            else {
                completionHandler(.performDefaultHandling, nil)
                return
            }
            note(PinnedSession.fingerprint(of: leaf))
            completionHandler(.useCredential, URLCredential(trust: trust))
        }
    }
}
