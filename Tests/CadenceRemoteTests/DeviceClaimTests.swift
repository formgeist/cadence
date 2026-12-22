import Testing
import Foundation
import CadenceCore
@testable import CadenceServer
@testable import CadenceRemote

/// Pairing a second device through one that is already paired, over TLS to a
/// real server: the path an Apple TV takes.
@Suite("Pairing a device through a paired one", .serialized)
struct DeviceClaimTests {

    @Test("A paired device vouches for a claim, and the new device trades it for its own key")
    func endToEnd() async throws {
        try await withServer { server in
            let phone = try await server.pair()
            let claim = DeviceClaim.make(name: "Living Room")
            try await phone.authorize(claim)
            // Vouching adds no device: that happens when the TV collects its key.
            #expect(await server.devices.all().map(\.name) == ["Test Phone"])

            let credentials = try await RemoteDeviceClaim.pair(
                claim, host: "127.0.0.1", port: server.port, serverName: "Test Mac")
            #expect(credentials.server.fingerprint == server.identity.fingerprint)
            #expect(await server.devices.all().map(\.name).sorted() == ["Living Room", "Test Phone"])

            // The key works, and is not the phone's.
            let tv = RemoteLibraryClient(credentials: credentials)
            _ = try await tv.connect()
            #expect(try await tv.artists().isEmpty == false)
            #expect(credentials.apiKey != phone.credentials.apiKey)
            #expect(credentials.deviceID != phone.credentials.deviceID)
        }
    }

    @Test("A claim works once")
    func once() async throws {
        try await withServer { server in
            let claim = DeviceClaim.make(name: "TV")
            try await server.pair().authorize(claim)
            _ = try await RemoteDeviceClaim.pair(claim, host: "127.0.0.1", port: server.port, serverName: "Mac")
            await expectError(.pairingRefused) {
                _ = try await RemoteDeviceClaim.pair(claim, host: "127.0.0.1", port: server.port, serverName: "Mac")
            }
            #expect(await server.devices.all().count == 2)
        }
    }

    @Test("A claim nobody vouched for is refused")
    func unauthorised() async throws {
        try await withServer { server in
            await expectError(.pairingRefused) {
                _ = try await RemoteDeviceClaim.pair(
                    DeviceClaim.make(name: "TV"), host: "127.0.0.1", port: server.port, serverName: "Mac")
            }
            #expect(await server.devices.all().isEmpty)
        }
    }

    @Test("A key that is not paired cannot vouch for a device")
    func needsAPairedKey() async throws {
        try await withServer { server in
            let phone = try await server.pair()
            try await server.devices.revoke(UUID(uuidString: phone.credentials.deviceID)!)
            await expectError(.notPaired) { try await phone.authorize(DeviceClaim.make(name: "TV")) }
        }
    }

    @Test("A server that does not know the secret is refused before the device sends anything else")
    func impostor() async throws {
        try await withServer { server in
            // The claim the Mac holds is for another secret, as if the TV
            // had reached a server the phone never vouched for.
            let phone = try await server.pair()
            let other = DeviceClaim.make(name: "TV")
            try await phone.authorize(other)
            let shown = DeviceClaim(secret: DeviceClaim.make(name: "x").secret, name: "TV")
            // Same name, different secret: the id is not one the Mac holds.
            await expectError(.pairingRefused) {
                _ = try await RemoteDeviceClaim.pair(shown, host: "127.0.0.1", port: server.port, serverName: "Mac")
            }
        }
    }

    @Test("The proof is bound to the certificate it is sent over")
    func proofCoversTheCertificate() async throws {
        let claim = DeviceClaim.make(name: "TV")
        let nonce = DeviceClaimProof.makeNonce()
        let proof = DeviceClaimProof.serverProof(secret: claim.secret, nonce: nonce, fingerprint: "aa")
        #expect(DeviceClaimProof.isValidServerProof(proof, secret: claim.secret, nonce: nonce, fingerprint: "AA"))
        // A relay shows its own certificate: the Mac's proof fails there.
        #expect(!DeviceClaimProof.isValidServerProof(proof, secret: claim.secret, nonce: nonce, fingerprint: "bb"))
        #expect(!DeviceClaimProof.isValidServerProof(proof, secret: claim.secret, nonce: "x" + nonce, fingerprint: "aa"))
        // The device's confirmation cannot stand in for the Mac's proof.
        let confirmation = DeviceClaimProof.deviceConfirmation(secret: claim.secret, nonce: nonce, fingerprint: "aa")
        #expect(confirmation != proof)
        #expect(!DeviceClaimProof.isValidServerProof(confirmation, secret: claim.secret, nonce: nonce, fingerprint: "aa"))
    }

    @Test("A Mac from before device claims answers newerServerNeeded, from either side")
    func olderMac() async throws {
        try await withServer(supportsClaims: false) { server in
            let claim = DeviceClaim.make(name: "TV")
            await expectError(.newerServerNeeded) { try await server.pair().authorize(claim) }
            await expectError(.newerServerNeeded) {
                _ = try await RemoteDeviceClaim.pair(claim, host: "127.0.0.1", port: server.port, serverName: "Mac")
            }
        }
    }

    @Test("The extension is advertised only when claims are on")
    func advertised() async throws {
        for supported in [true, false] {
            try await withServer(supportsClaims: supported) { server in
                var components = URLComponents()
                components.scheme = "https"; components.host = "127.0.0.1"; components.port = Int(server.port)
                components.path = "/rest/getOpenSubsonicExtensions"
                components.queryItems = [.init(name: "f", value: "json")]
                let session = PinnedSession(fingerprint: server.identity.fingerprint, timeout: 5)
                defer { session.invalidate() }
                let (data, _) = try await session.data(for: URLRequest(url: components.url!))
                #expect(String(decoding: data, as: UTF8.self).contains("cadenceDeviceClaims") == supported)
            }
        }
    }

    @Test("The QR payload reads back what it wrote, and refuses what it did not write")
    func payload() throws {
        let claim = DeviceClaim.make(name: "Living Room")
        #expect(try DeviceClaim(url: #require(claim.url)) == claim)
        #expect(throws: DeviceClaim.ParseError.self) { try DeviceClaim(url: URL(string: "cadence://pair?v=1")!) }
        #expect(throws: DeviceClaim.ParseError.unsupportedVersion(2)) {
            try DeviceClaim(url: URL(string: "cadence://claim?v=2&secret=\(claim.secret)&name=TV")!)
        }
        #expect(throws: DeviceClaim.ParseError.malformed("secret")) {
            try DeviceClaim(url: URL(string: "cadence://claim?v=1&secret=short&name=TV")!)
        }
        #expect(throws: DeviceClaim.ParseError.malformed("fields")) {
            try DeviceClaim(url: URL(string: "cadence://claim?v=1&secret=\(claim.secret)&name=TV&x=1")!)
        }
    }
}

@Suite("Device claims on the server")
struct DeviceClaimServerTests {

    private func make(clock: Clock) async throws -> (DeviceClaims, PairedDeviceStore, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cadence-claims-\(UUID().uuidString)")
        let devices = try PairedDeviceStore(fileURL: directory.appendingPathComponent("devices.json"))
        return (DeviceClaims(devices: devices, fingerprint: "ab", now: { clock.now }), devices, directory)
    }

    final class Clock: @unchecked Sendable {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
    }

    @Test("A claim expires after five minutes")
    func expires() async throws {
        let clock = Clock()
        let (claims, devices, directory) = try await make(clock: clock)
        defer { try? FileManager.default.removeItem(at: directory) }
        let claim = DeviceClaim.make(name: "TV")
        let id = try #require(await claims.authorize(secret: claim.secret, name: claim.name)).claim
        let nonce = DeviceClaimProof.makeNonce()
        #expect(await claims.proof(claim: id, nonce: nonce) != nil)
        clock.now += 301
        #expect(await claims.proof(claim: id, nonce: nonce) == nil)
        let confirmation = DeviceClaimProof.deviceConfirmation(secret: claim.secret, nonce: nonce, fingerprint: "ab")
        #expect(await claims.redeem(claim: id, nonce: nonce, confirmation: confirmation) == nil)
        #expect(await devices.all().isEmpty)
    }

    @Test("Wrong confirmations cancel the claim, and the right one then fails too")
    func attempts() async throws {
        let clock = Clock()
        let (claims, devices, directory) = try await make(clock: clock)
        defer { try? FileManager.default.removeItem(at: directory) }
        let claim = DeviceClaim.make(name: "TV")
        let id = try #require(await claims.authorize(secret: claim.secret, name: claim.name)).claim
        let nonce = DeviceClaimProof.makeNonce()
        for _ in 0..<5 {
            #expect(await claims.redeem(claim: id, nonce: nonce, confirmation: "AAAA") == nil)
        }
        let right = DeviceClaimProof.deviceConfirmation(secret: claim.secret, nonce: nonce, fingerprint: "ab")
        #expect(await claims.redeem(claim: id, nonce: nonce, confirmation: right) == nil)
        #expect(await devices.all().isEmpty)
    }

    @Test("A confirmation made for another certificate is refused")
    func otherCertificate() async throws {
        let clock = Clock()
        let (claims, devices, directory) = try await make(clock: clock)
        defer { try? FileManager.default.removeItem(at: directory) }
        let claim = DeviceClaim.make(name: "TV")
        let id = try #require(await claims.authorize(secret: claim.secret, name: claim.name)).claim
        let nonce = DeviceClaimProof.makeNonce()
        let relayed = DeviceClaimProof.deviceConfirmation(secret: claim.secret, nonce: nonce, fingerprint: "cd")
        #expect(await claims.redeem(claim: id, nonce: nonce, confirmation: relayed) == nil)
        #expect(await devices.all().isEmpty)
    }

    @Test("Only a few claims wait at once, and a malformed secret is not one")
    func limits() async throws {
        let clock = Clock()
        let (claims, _, directory) = try await make(clock: clock)
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(await claims.authorize(secret: "short", name: "TV") == nil)
        for _ in 0..<DeviceClaims.maximumPending {
            #expect(await claims.authorize(secret: DeviceClaim.make(name: "x").secret, name: "TV") != nil)
        }
        #expect(await claims.authorize(secret: DeviceClaim.make(name: "x").secret, name: "TV") == nil)
        clock.now += 301
        #expect(await claims.authorize(secret: DeviceClaim.make(name: "x").secret, name: "TV") != nil)
    }
}
