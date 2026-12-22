import Foundation
import CadenceCore

/// Devices that a paired device has vouched for, and that have not yet
/// collected their keys: how an Apple TV, which cannot scan the Mac's QR
/// code, is paired.
///
/// 1. The TV shows a QR code holding a one-time secret (`DeviceClaim`).
/// 2. A paired device scans it and sends the secret and the name to the Mac,
///    with its API key (`authorize`). The Mac keeps them for five minutes.
///    No device exists yet.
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

    private struct Pending {
        var secret: String
        var name: String
        var expiresAt: Date
        var attemptsLeft: Int
    }

    private let devices: PairedDeviceStore
    /// Fingerprint of this server's certificate, lowercase hex: what a device
    /// that connects here sees.
    private let fingerprint: String
    private let lifetime: TimeInterval
    private let maximumAttempts: Int
    private let now: @Sendable () -> Date
    /// By claim id.
    private var pending: [String: Pending] = [:]

    public init(devices: PairedDeviceStore, fingerprint: String, lifetime: TimeInterval = 300,
                maximumAttempts: Int = 5, now: @escaping @Sendable () -> Date = Date.init) {
        self.devices = devices
        self.fingerprint = fingerprint.lowercased()
        self.lifetime = lifetime
        self.maximumAttempts = maximumAttempts
        self.now = now
    }

    public struct Authorized: Sendable, Equatable {
        public var claim: String
        public var expiresAt: Date
    }

    /// Remembers a claim a paired device vouches for. Nil when the secret is
    /// not one, or too many claims are waiting.
    public func authorize(secret: String, name: String) -> Authorized? {
        expire()
        guard DeviceClaimProof.isSecret(secret) else { return nil }
        let id = DeviceClaimProof.claimID(secret: secret)
        guard pending[id] != nil || pending.count < Self.maximumPending else { return nil }
        let expiresAt = now().addingTimeInterval(lifetime)
        pending[id] = Pending(secret: secret, name: name, expiresAt: expiresAt,
                              attemptsLeft: maximumAttempts)
        return Authorized(claim: id, expiresAt: expiresAt)
    }

    /// The Mac's proof that it holds the claim's secret, for the connection
    /// the device is on. Does not spend the claim. Nil for an unknown or
    /// expired claim or a malformed nonce.
    public func proof(claim: String, nonce: String) -> String? {
        expire()
        guard DeviceClaimProof.isNonce(nonce), let entry = pending[claim] else { return nil }
        return DeviceClaimProof.serverProof(secret: entry.secret, nonce: nonce, fingerprint: fingerprint)
    }

    /// Pairs the device that proves it holds the secret and has seen this
    /// server's fingerprint. A wrong confirmation counts as an attempt, and
    /// the last one cancels the claim.
    public func redeem(
        claim: String, nonce: String, confirmation: String
    ) async -> (device: PairedDevice, apiKey: String)? {
        expire()
        guard DeviceClaimProof.isNonce(nonce), var entry = pending[claim] else { return nil }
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
