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

    /// The questions the Mac asked, and what it was told.
    final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var requests: [DeviceClaims.Request] = []
        private(set) var cancelled = false
        var all: [DeviceClaims.Request] { lock.withLock { requests } }
        func note(_ request: DeviceClaims.Request) { lock.withLock { requests.append(request) } }
        func noteCancelled() { lock.withLock { cancelled = true } }
        var wasCancelled: Bool { lock.withLock { cancelled } }
    }

    @Test("The Mac asks, naming the new device and the one that vouched, and a yes lets it in")
    func approved() async throws {
        let asked = Asked()
        try await withServer(claimApproval: { asked.note($0); return true }) { server in
            let claim = DeviceClaim.make(name: "Living Room")
            try await server.pair().authorize(claim)
            _ = try await RemoteDeviceClaim.pair(
                claim, host: "127.0.0.1", port: server.port, serverName: "Mac")
            #expect(asked.all == [.init(deviceName: "Living Room", voucherName: "Test Phone")])
            #expect(await server.devices.all().count == 2)
        }
    }

    @Test("A no refuses the claim like any other refusal, and no device is added")
    func denied() async throws {
        try await withServer(claimApproval: { _ in false }) { server in
            let claim = DeviceClaim.make(name: "Living Room")
            try await server.pair().authorize(claim)
            await expectError(.pairingRefused) {
                _ = try await RemoteDeviceClaim.pair(
                    claim, host: "127.0.0.1", port: server.port, serverName: "Mac",
                    pollInterval: .milliseconds(20))
            }
            #expect(await server.devices.all().map(\.name) == ["Test Phone"])
            // And it stays refused: the claim is gone, not paused.
            await expectError(.pairingRefused) {
                _ = try await RemoteDeviceClaim.pair(
                    claim, host: "127.0.0.1", port: server.port, serverName: "Mac",
                    pollInterval: .milliseconds(20))
            }
        }
    }

    @Test("A question nobody answers times out as a no, and is taken away")
    func timeout() async throws {
        let asked = Asked()
        try await withServer(claimApproval: { request in
            asked.note(request)
            // Never answers; ends only when cancelled, as the prompt does.
            await withTaskCancellationHandler {
                try? await Task.sleep(for: .seconds(60))
            } onCancel: { asked.noteCancelled() }
            return true
        }, claimApprovalTimeout: 0.2) { server in
            let claim = DeviceClaim.make(name: "Living Room")
            try await server.pair().authorize(claim)
            await expectError(.pairingRefused) {
                _ = try await RemoteDeviceClaim.pair(
                    claim, host: "127.0.0.1", port: server.port, serverName: "Mac",
                    pollInterval: .milliseconds(50))
            }
            #expect(asked.all.count == 1)
            #expect(asked.wasCancelled)
            #expect(await server.devices.all().map(\.name) == ["Test Phone"])
        }
    }

    @Test("The TV waits while the Mac is asking, then gets its key when the user allows it")
    func waitsForTheUser() async throws {
        // The user says yes only once the TV has been told to wait, so the
        // test does not depend on how fast the connection is made.
        let told = Told()
        try await withServer(claimApproval: { _ in
            for _ in 0..<500 where !told.value { try? await Task.sleep(for: .milliseconds(10)) }
            return told.value
        }) { server in
            let claim = DeviceClaim.make(name: "Living Room")
            try await server.pair().authorize(claim)
            let credentials = try await RemoteDeviceClaim.pair(
                claim, host: "127.0.0.1", port: server.port, serverName: "Mac",
                pollInterval: .milliseconds(50), awaitingApproval: { told.set() })
            #expect(told.value)
            #expect(await server.devices.all().count == 2)
            _ = try await RemoteLibraryClient(credentials: credentials).connect()
        }
    }

    @Test("Waiting longer than the TV is willing to is a refusal, and a second vouch does not ask again")
    func impatientAndRepeated() async throws {
        let asked = Asked()
        try await withServer(claimApproval: { request in
            asked.note(request)
            try? await Task.sleep(for: .seconds(30))
            return true
        }) { server in
            let claim = DeviceClaim.make(name: "Living Room")
            let phone = try await server.pair()
            try await phone.authorize(claim)
            try await phone.authorize(claim)
            await expectError(.pairingRefused) {
                _ = try await RemoteDeviceClaim.pair(
                    claim, host: "127.0.0.1", port: server.port, serverName: "Mac",
                    approvalTimeout: 0.3, pollInterval: .milliseconds(50))
            }
            #expect(asked.all.count == 1)
            #expect(await server.devices.all().count == 1)
        }
    }

    final class Told: @unchecked Sendable {
        private let lock = NSLock()
        private var flag = false
        func set() { lock.withLock { flag = true } }
        var value: Bool { lock.withLock { flag } }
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

    private func make(
        clock: Clock, approval: @escaping DeviceClaims.Approval = { _ in true }
    ) async throws -> (DeviceClaims, PairedDeviceStore, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cadence-claims-\(UUID().uuidString)")
        let devices = try PairedDeviceStore(fileURL: directory.appendingPathComponent("devices.json"))
        return (DeviceClaims(devices: devices, fingerprint: "ab", approval: approval,
                             now: { clock.now }), devices, directory)
    }

    /// Waits for the approval, which is asked in the background, to be given.
    private func settle(_ claims: DeviceClaims, _ id: String, _ nonce: String) async throws {
        for _ in 0..<200 {
            if await claims.proof(claim: id, nonce: nonce) != .awaitingApproval { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("The claim was never approved")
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
        let id = try #require(await claims.authorize(secret: claim.secret, name: claim.name, voucher: "Phone")).claim
        let nonce = DeviceClaimProof.makeNonce()
        try await settle(claims, id, nonce)
        #expect(await claims.proof(claim: id, nonce: nonce) != .refused)
        clock.now += 301
        #expect(await claims.proof(claim: id, nonce: nonce) == .refused)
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
        let id = try #require(await claims.authorize(secret: claim.secret, name: claim.name, voucher: "Phone")).claim
        let nonce = DeviceClaimProof.makeNonce()
        try await settle(claims, id, nonce)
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
        let id = try #require(await claims.authorize(secret: claim.secret, name: claim.name, voucher: "Phone")).claim
        let nonce = DeviceClaimProof.makeNonce()
        try await settle(claims, id, nonce)
        let relayed = DeviceClaimProof.deviceConfirmation(secret: claim.secret, nonce: nonce, fingerprint: "cd")
        #expect(await claims.redeem(claim: id, nonce: nonce, confirmation: relayed) == nil)
        #expect(await devices.all().isEmpty)
    }

    @Test("Only a few claims wait at once, and a malformed secret is not one")
    func limits() async throws {
        let clock = Clock()
        let (claims, _, directory) = try await make(clock: clock)
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(await claims.authorize(secret: "short", name: "TV", voucher: "Phone") == nil)
        for _ in 0..<DeviceClaims.maximumPending {
            #expect(await claims.authorize(secret: DeviceClaim.make(name: "x").secret, name: "TV", voucher: "Phone") != nil)
        }
        #expect(await claims.authorize(secret: DeviceClaim.make(name: "x").secret, name: "TV", voucher: "Phone") == nil)
        clock.now += 301
        #expect(await claims.authorize(secret: DeviceClaim.make(name: "x").secret, name: "TV", voucher: "Phone") != nil)
    }
}

@Suite("Approving a claim on the server")
struct DeviceClaimApprovalTests {

    @Test("Until the user answers, the claim can be neither proven nor redeemed")
    func nothingBeforeTheAnswer() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cadence-claims-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let devices = try PairedDeviceStore(fileURL: directory.appendingPathComponent("devices.json"))
        let gate = AsyncStream<Void>.makeStream()
        let claims = DeviceClaims(devices: devices, fingerprint: "ab", approval: { _ in
            for await _ in gate.stream { return true }
            return false
        })
        let claim = DeviceClaim.make(name: "TV")
        let id = try #require(await claims.authorize(secret: claim.secret, name: "TV", voucher: "Phone")).claim
        let nonce = DeviceClaimProof.makeNonce()
        #expect(await claims.proof(claim: id, nonce: nonce) == .awaitingApproval)
        let confirmation = DeviceClaimProof.deviceConfirmation(secret: claim.secret, nonce: nonce, fingerprint: "ab")
        #expect(await claims.redeem(claim: id, nonce: nonce, confirmation: confirmation) == nil)
        #expect(await devices.all().isEmpty)

        gate.continuation.yield()
        for _ in 0..<200 where await claims.proof(claim: id, nonce: nonce) == .awaitingApproval {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await claims.redeem(claim: id, nonce: nonce, confirmation: confirmation) != nil)
        #expect(await devices.all().map(\.name) == ["TV"])
    }

    @Test("A claim that is not approved cannot be proven by an unknown id either way")
    func unknown() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cadence-claims-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let devices = try PairedDeviceStore(fileURL: directory.appendingPathComponent("devices.json"))
        let claims = DeviceClaims(devices: devices, fingerprint: "ab", approval: { _ in false })
        #expect(await claims.proof(claim: "nope", nonce: DeviceClaimProof.makeNonce()) == .refused)
    }
}
