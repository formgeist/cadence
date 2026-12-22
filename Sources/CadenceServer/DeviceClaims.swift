import Foundation
import CadenceCore

/// Devices that a paired device has vouched for, and that have not yet
/// collected their keys: how an Apple TV, which cannot scan the Mac's QR
/// code, is paired.
///
/// 1. The TV shows a QR code holding a one-time secret (`DeviceClaim`).
/// 2. A paired device scans it and sends the secret and the name to the Mac,
///    with its API key (`authorize`). The Mac keeps them for five minutes
///    and asks the user, on the Mac, whether to let this device in, naming
///    it and the device that vouched for it. Until the user allows it, the
///    claim cannot be proven or redeemed; denied, or unanswered for a
///    minute, it is dropped. No device exists yet.
/// 3. The TV finds the Mac, sends a nonce, and the Mac answers with an HMAC
///    keyed by the secret over the nonce and the certificate fingerprint of
///    the connection (`proof`). The TV checks it against the fingerprint it
///    saw. Only the Mac the phone vouched for knows the secret, and an
///    impostor's certificate has another fingerprint, so the TV rejects it
///    before it sends anything it could use.
/// 4. The TV pins that fingerprint and sends its own HMAC (`redeem`). The Mac
///    checks it, spends the claim and pairs the device.
///
/// Like a pairing code, a claim works once, expires, and allows few attempts,
/// and every refusal looks the same. The secret itself is sent only from the
/// phone to the Mac, over the phone's pinned connection.
public actor DeviceClaims {

    public static let maximumPending = 8

    /// What the user is asked on the Mac. Names are cleaned, as they are
    /// before they are shown anywhere else.
    public struct Request: Sendable, Equatable {
        /// The device that wants a key, as it named itself.
        public var deviceName: String
        /// The paired device that vouched for it.
        public var voucherName: String
    }

    /// Asks the user. Returns true to let the device in. It is cancelled
    /// when the wait runs out, and should then take its question away.
    public typealias Approval = @Sendable (Request) async -> Bool

    /// What a request for the Mac's proof is answered with.
    public enum ProofResult: Sendable, Equatable {
        case proof(String)
        /// The user has not answered yet. Ask again shortly.
        case awaitingApproval
        /// Unknown, expired, used, denied or timed out: all one answer.
        case refused
    }

    private struct Pending {
        var secret: String
        var name: String
        var expiresAt: Date
        var attemptsLeft: Int
        var approved = false
    }

    private let devices: PairedDeviceStore
    /// Fingerprint of this server's certificate, lowercase hex: what a device
    /// that connects here sees.
    private let fingerprint: String
    private let lifetime: TimeInterval
    private let approvalTimeout: TimeInterval
    private let approval: Approval
    private let maximumAttempts: Int
    private let now: @Sendable () -> Date
    /// By claim id.
    private var pending: [String: Pending] = [:]

    /// - Parameters:
    ///   - approval: Required, so a server cannot be built that lets devices
    ///     in without asking. An app with nothing to ask with passes one
    ///     that returns false.
    ///   - approvalTimeout: How long the user has to answer.
    public init(devices: PairedDeviceStore, fingerprint: String, approval: @escaping Approval,
                approvalTimeout: TimeInterval = 60, lifetime: TimeInterval = 300,
                maximumAttempts: Int = 5, now: @escaping @Sendable () -> Date = Date.init) {
        self.devices = devices
        self.approval = approval
        self.approvalTimeout = approvalTimeout
        self.fingerprint = fingerprint.lowercased()
        self.lifetime = lifetime
        self.maximumAttempts = maximumAttempts
        self.now = now
    }

    public struct Authorized: Sendable, Equatable {
        public var claim: String
        public var expiresAt: Date
    }

    /// Remembers a claim a paired device vouches for, and asks the user
    /// about it. Returns at once; the answer arrives later. Nil when the
    /// secret is not one, or too many claims are waiting. Vouching again for
    /// a claim already held changes nothing and asks nothing more.
    public func authorize(secret: String, name: String, voucher: String) -> Authorized? {
        expire()
        guard DeviceClaimProof.isSecret(secret) else { return nil }
        let id = DeviceClaimProof.claimID(secret: secret)
        if let held = pending[id] { return Authorized(claim: id, expiresAt: held.expiresAt) }
        guard pending.count < Self.maximumPending else { return nil }
        let expiresAt = now().addingTimeInterval(lifetime)
        pending[id] = Pending(secret: secret, name: name, expiresAt: expiresAt,
                              attemptsLeft: maximumAttempts)
        let request = Request(deviceName: PairedDeviceStore.cleaned(name),
                              voucherName: PairedDeviceStore.cleaned(voucher))
        Task { await self.ask(id, request) }
        return Authorized(claim: id, expiresAt: expiresAt)
    }

    /// Races the user's answer against the timeout. Only a yes keeps the
    /// claim; a no, a timeout and a claim that went away meanwhile do not.
    private func ask(_ id: String, _ request: Request) async {
        let approval = approval, timeout = approvalTimeout
        let allowed = await withTaskGroup(of: Bool.self) { group in
            group.addTask { await approval(request) }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeout))
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        if allowed, pending[id] != nil {
            pending[id]?.approved = true
        } else {
            pending[id] = nil
        }
    }

    /// The Mac's proof that it holds the claim's secret, for the connection
    /// the device is on. Does not spend the claim. Nil for an unknown or
    /// expired claim or a malformed nonce.
    public func proof(claim: String, nonce: String) -> ProofResult {
        expire()
        guard DeviceClaimProof.isNonce(nonce), let entry = pending[claim] else { return .refused }
        guard entry.approved else { return .awaitingApproval }
        return .proof(DeviceClaimProof.serverProof(
            secret: entry.secret, nonce: nonce, fingerprint: fingerprint))
    }

    /// Pairs the device that proves it holds the secret and has seen this
    /// server's fingerprint. A wrong confirmation counts as an attempt, and
    /// the last one cancels the claim.
    public func redeem(
        claim: String, nonce: String, confirmation: String
    ) async -> (device: PairedDevice, apiKey: String)? {
        expire()
        guard DeviceClaimProof.isNonce(nonce), var entry = pending[claim], entry.approved
        else { return nil }
        guard DeviceClaimProof.isValidDeviceConfirmation(
            confirmation, secret: entry.secret, nonce: nonce, fingerprint: fingerprint)
        else {
            entry.attemptsLeft -= 1
            pending[claim] = entry.attemptsLeft > 0 ? entry : nil
            return nil
        }
        // Spent before anything is awaited, as `PairingSession` does: a
        // second request with the same claim must find it gone.
        pending[claim] = nil
        return try? await devices.pair(named: entry.name)
    }

    private func expire() {
        let moment = now()
        pending = pending.filter { $0.value.expiresAt > moment }
    }
}
