import Foundation
import CadenceCore
import CadenceLibrary
import CadenceServer

/// Memories, for the library on this device.
///
/// The sharing protocol has no memories at all: a Mac keeps its notes to
/// itself. A phone's library keeps its own, in its own store, and the app
/// reads and writes them through these. Albums and songs are named by the
/// ids the screens hold (an album's stable id, `tr-…` for a song); a memory
/// is named by its own UUID, which never goes on the wire.
extension LocalLibrary {

    /// Every memory, newest first.
    public func memories() async throws -> [Memory] {
        try await store.memories().sorted(by: Memory.newestFirst)
    }

    /// The notes on an album: about the record itself or any song on it,
    /// newest first.
    public func memories(onAlbum id: String) async throws -> [Memory] {
        guard let key = try await store.albumKey(forStableID: id) else {
            throw EditError.unknownID(id)
        }
        return Memory.about(album: key, in: try await store.memories())
    }

    /// Keeps a note about a whole album. Text is trimmed and capped at
    /// `Memory.maximumLength`; nothing is saved, and nil returned, when it
    /// is empty.
    @discardableResult
    public func addMemory(_ text: String, toAlbum id: String) async throws -> Memory? {
        guard let key = try await store.albumKey(forStableID: id),
              try await store.album(for: key) != nil else {
            throw EditError.unknownID(id)
        }
        return try await add(text, about: .album(key))
    }

    /// Keeps a note about one song, as it is on its album.
    @discardableResult
    public func addMemory(_ text: String, toSong id: String) async throws -> Memory? {
        guard let trackID = WireID.track(from: id),
              let track = try await store.track(withID: trackID) else {
            throw EditError.unknownID(id)
        }
        return try await add(text, about: Memory.Subject(track: track))
    }

    /// Rewrites a note. Emptying it deletes it, as on the Mac.
    public func changeMemory(_ id: Memory.ID, to text: String) async throws {
        guard var memory = try await store.memories().first(where: { $0.id == id }) else {
            throw EditError.unknownID(id.uuidString)
        }
        guard let cleaned = Memory.cleaned(text) else {
            try await store.deleteMemory(id)
            return
        }
        guard cleaned != memory.text else { return }
        memory.text = cleaned
        memory.updatedAt = Date()
        try await store.saveMemory(memory)
    }

    public func deleteMemory(_ id: Memory.ID) async throws {
        try await store.deleteMemory(id)
    }

    private func add(_ text: String, about subject: Memory.Subject) async throws -> Memory? {
        guard let cleaned = Memory.cleaned(text) else { return nil }
        let memory = Memory(subject: subject, text: cleaned)
        try await store.saveMemory(memory)
        return memory
    }
}
