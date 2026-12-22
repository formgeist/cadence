import Foundation
import CryptoKit

/// What an Apple TV shows as a QR code to be paired by a device that is
/// already paired: a one-time secret and the name the new device wants.
///
///     cadence://claim?v=1&secret=…&name=Living%20Room
///
/// A TV has no camera, so it cannot scan the Mac's code. It shows its own,
/// and a paired phone scans it and tells the Mac (see `getCadenceDeviceClaim`
/// in docs/library-server.md). The secret is 256 random bits from the TV's
/// random generator, used once, and what the TV and the Mac later use to
/// prove to each other that they were introduced by someone who held it.
///
/// Like `PairingPayload`, this is input from the outside world: anyone can
/// print a QR code. `init(url:)` accepts exactly what `url` produces.
public struct DeviceClaim: Sendable, Equatable {

    public static let version = 1

    /// 43 characters of URL-safe base64: 256 bits.
    public var secret: String
    /// How the device appears in the Mac's list of paired devices.
    public var name: String

    public enum ParseError: Error, Equatable {
        case notADeviceClaim
        case unsupportedVersion(Int)
        case malformed(String)
    }

    public init(secret: String, name: String) {
        self.secret = secret
        self.name = name
    }

    /// A claim with a fresh secret.
    public static func make(name: String) -> DeviceClaim {
        var bytes = [UInt8](repeating: 0, count: 32)
        // A secret that is not random is no secret. If the generator fails, stop.
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            fatalError("The system random generator is unavailable.")
        }
        return DeviceClaim(secret: DeviceClaimProof.base64URL(Data(bytes)), name: name)
    }

    /// The text to put in the QR code.
    public var url: URL? {
        var components = URLComponents()
        components.scheme = "cadence"
        components.host = "claim"
        components.queryItems = [
            URLQueryItem(name: "v", value: String(Self.version)),
            URLQueryItem(name: "secret", value: secret),
            URLQueryItem(name: "name", value: name),
        ]
        return components.url
    }

    /// Reads a scanned code. Throws for anything that is not exactly a
    /// device claim this version understands.
    public init(url: URL) throws {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == "cadence", components.host == "claim",
              components.path.isEmpty, components.user == nil, components.port == nil,
              components.fragment == nil, let items = components.queryItems else {
            throw ParseError.notADeviceClaim
        }
        var fields: [String: String] = [:]
        for item in items {
            guard let value = item.value, fields[item.name] == nil else {
                throw ParseError.malformed(item.name)
            }
            fields[item.name] = value
        }
        guard let versionText = fields["v"], versionText.utf8.count <= 4,
              !versionText.isEmpty, versionText.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
              let version = Int(versionText) else { throw ParseError.malformed("v") }
        guard version == Self.version else { throw ParseError.unsupportedVersion(version) }
        guard Set(fields.keys) == ["v", "secret", "name"] else { throw ParseError.malformed("fields") }
        guard let secret = fields["secret"], DeviceClaimProof.isSecret(secret) else {
            throw ParseError.malformed("secret")
        }
        guard let name = fields["name"], !name.isEmpty, name.count <= 64,
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { throw ParseError.malformed("name") }
        self.init(secret: secret, name: name)
    }
}

/// The arithmetic both ends of a device claim share, so the Mac and the TV
/// cannot drift apart on what is signed.
///
/// The secret is never sent to the device being claimed, nor over the
/// network by it. What crosses the TV's connection is an id derived from the
/// secret, a nonce, and two HMACs keyed by the secret. Each HMAC covers the
/// nonce and the certificate fingerprint of the connection it travels on,
/// each under its own label, so neither can be replayed as the other.
public enum DeviceClaimProof {

    /// The secret's length in characters: 32 bytes, URL-safe base64, no padding.
    public static let secretLength = 43

    public static func isSecret(_ text: String) -> Bool {
        text.utf8.count == secretLength && text.utf8.allSatisfy(isBase64URLByte)
    }

    /// 16 to 64 bytes of nonce, as URL-safe base64.
    public static func isNonce(_ text: String) -> Bool {
        (22...86).contains(text.utf8.count) && text.utf8.allSatisfy(isBase64URLByte)
    }

    private static func isBase64URLByte(_ byte: UInt8) -> Bool {
        (byte >= 48 && byte <= 57) || (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122)
            || byte == 45 || byte == 95
    }

    /// A fresh nonce.
    public static func makeNonce() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            fatalError("The system random generator is unavailable.")
        }
        return base64URL(Data(bytes))
    }

    /// Names a claim on the wire without revealing its secret: the SHA-256 of
    /// the secret under a label, in lowercase hex.
    public static func claimID(secret: String) -> String {
        SHA256.hash(data: Data("cadence-claim/1/id\0\(secret)".utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    /// What the Mac sends to show it holds the secret, over the connection
    /// whose certificate has `fingerprint`.
    public static func serverProof(secret: String, nonce: String, fingerprint: String) -> String {
        base64URL(Data(mac(secret, "server", nonce, fingerprint)))
    }

    /// What the device sends to ask for its key, once it has checked the
    /// Mac's proof.
    public static func deviceConfirmation(secret: String, nonce: String, fingerprint: String) -> String {
        base64URL(Data(mac(secret, "device", nonce, fingerprint)))
    }

    /// Whether `proof` is the server proof for these inputs, compared in
    /// constant time.
    public static func isValidServerProof(
        _ proof: String, secret: String, nonce: String, fingerprint: String
    ) -> Bool {
        isValid(proof, secret, "server", nonce, fingerprint)
    }

    public static func isValidDeviceConfirmation(
        _ confirmation: String, secret: String, nonce: String, fingerprint: String
    ) -> Bool {
        isValid(confirmation, secret, "device", nonce, fingerprint)
    }

    private static func isValid(
        _ code: String, _ secret: String, _ role: String, _ nonce: String, _ fingerprint: String
    ) -> Bool {
        guard let data = decodeBase64URL(code) else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(
            data, authenticating: message(role, nonce, fingerprint),
            using: SymmetricKey(data: Data(secret.utf8)))
    }

    private static func mac(_ secret: String, _ role: String, _ nonce: String, _ fingerprint: String)
        -> HMAC<SHA256>.MAC {
        HMAC<SHA256>.authenticationCode(
            for: message(role, nonce, fingerprint), using: SymmetricKey(data: Data(secret.utf8)))
    }

    private static func message(_ role: String, _ nonce: String, _ fingerprint: String) -> Data {
        Data("cadence-claim/1/\(role)\0\(nonce)\0\(fingerprint.lowercased())".utf8)
    }

    public static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decodeBase64URL(_ text: String) -> Data? {
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        return Data(base64Encoded: base64)
    }
}
