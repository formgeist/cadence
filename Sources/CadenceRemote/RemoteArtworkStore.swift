import Foundation
import CryptoKit
import CadenceCore

/// Cover art from another Mac, as the `ArtworkStore` the Mac app draws with.
///
/// A remote track's `artworkID` is the server's cover art id, so a cover is
/// fetched by the id the app already holds. Each answer is kept on disk,
/// one file per id and size, so a grid scrolled twice asks the Mac once, and
/// covers still show while the Mac is asleep. File names are a digest of the
/// id and size: the id is the server's, and is not trusted as a path.
///
/// **A few at a time.** A grid asks for every cover it shows at once, which
/// on a fresh pairing is hundreds. Sent together they queue inside
/// `URLSession`, and a request's timeout runs while it waits there, so most
/// of a large burst used to fail as "unreachable" with the Mac answering
/// fine. They now wait here instead, where no clock is running.
///
/// **Absent is not missing.** A cover the Mac says it does not have is nil,
/// drawn as a placeholder for good. A cover that could not be asked for —
/// the Mac asleep, busy or slow — throws, so the app can ask again later
/// rather than remember it as having no art.
///
/// Read-only, like `RemoteLibraryStore`: storing a cover throws
/// `RemoteError.readOnly`.
public final class RemoteArtworkStore: ArtworkStore {

    private let client: RemoteLibraryClient
    public let directory: URL
    private let requests: RequestGate

    /// - Parameter concurrentRequests: Covers asked of the Mac at once.
    public init(client: RemoteLibraryClient, directory: URL, concurrentRequests: Int = 4) {
        self.client = client
        self.directory = directory
        requests = RequestGate(limit: concurrentRequests)
    }

    public func store(_ data: Data) async throws -> Artwork.ID {
        throw RemoteError.readOnly
    }

    public func thumbnail(for id: Artwork.ID, maxPixelSize: Int) async throws -> Data? {
        try await cover(id, size: maxPixelSize)
    }

    public func full(for id: Artwork.ID) async throws -> Data? {
        try await cover(id, size: nil)
    }

    /// The cached bytes, or the Mac's answer. Nil for a cover the Mac does
    /// not have. Throws when the cover is neither cached nor reachable.
    private func cover(_ id: Artwork.ID, size: Int?) async throws -> Data? {
        let file = file(for: id, size: size)
        if let cached = try? Data(contentsOf: file) { return cached }
        await requests.enter()
        do {
            let data = try await fetch(id, size: size, to: file)
            await requests.leave()
            return data
        } catch {
            await requests.leave()
            throw error
        }
    }

    private func fetch(_ id: Artwork.ID, size: Int?, to file: URL) async throws -> Data? {
        // Another request for the same cover may have landed while this one
        // waited its turn.
        if let cached = try? Data(contentsOf: file) { return cached }
        try Task.checkCancellation()
        do {
            let data = try await client.coverArt(id: id, size: size)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
            return data
        } catch RemoteError.notFound {
            return nil
        }
    }

    private func file(for id: Artwork.ID, size: Int?) -> URL {
        let name = "\(id)\u{0}\(size.map(String.init) ?? "full")"
        let digest = SHA256.hash(data: Data(name.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(digest)
    }

    /// Forgets every cached cover, as when the pairing is removed.
    public func removeAll() {
        try? FileManager.default.removeItem(at: directory)
    }
}

/// At most `limit` holders at once; the rest wait their turn in order.
private actor RequestGate {
    private let limit: Int
    private var active = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) { self.limit = max(1, limit) }

    func enter() async {
        if active < limit {
            active += 1
            return
        }
        // The place is handed over by `leave()`, so `active` stays counted.
        await withCheckedContinuation { waiting.append($0) }
    }

    func leave() {
        if waiting.isEmpty {
            active -= 1
        } else {
            waiting.removeFirst().resume()
        }
    }
}
