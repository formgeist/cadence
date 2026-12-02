import Foundation
import CadenceLibrary

/// A folder outside the app that the person linked to the library with the
/// folder picker: in iCloud Drive, On My iPhone, on a USB drive or a network
/// share.
public struct LinkedFolder: Sendable, Equatable, Identifiable {
    public let id: UUID
    /// Where the folder is, or where it was last seen when it is unavailable.
    public var url: URL
    public var name: String { url.lastPathComponent }
    /// False while the folder can't be reached: a drive unplugged, a share
    /// offline, a folder deleted. Its tracks stay in the library.
    public var isAvailable: Bool
}

/// The linked folders, kept as bookmarks in a file in the library's data
/// folder, and access to each held open while the library is open.
///
/// Unlike `SecurityScopedFolders`, which the Mac uses for its own folders, a
/// bookmark that no longer resolves is kept, not dropped: on a phone that is
/// usually a USB drive or share that will be back, and dropping it would cost
/// the person that folder's place in their library.
actor LinkedFolders {

    private struct Record: Codable {
        var id: UUID
        var bookmark: Data
        /// The folder's path when last resolved, to notice that it moved.
        var path: String
    }

    /// A folder whose bookmark now resolves somewhere else.
    struct Move: Sendable {
        var from: URL
        var to: URL
    }

    enum LinkError: Error, Equatable {
        /// The folder is, contains or sits inside one already in the
        /// library.
        case overlaps(URL)
        /// The folder could not be read or bookmarked.
        case unreadable
    }

    private let file: URL
    private var records: [Record] = []
    private var resolved: [UUID: URL] = [:]
    /// Folders whose security scope this holds open, to be closed again.
    private var open: [UUID: URL] = [:]

    init(file: URL) {
        self.file = file
    }

    deinit {
        for url in open.values { url.stopAccessingSecurityScopedResource() }
    }

    /// Reads the bookmarks, opens access to every folder that resolves, and
    /// reports those that resolved to a new path. Bookmarks the system calls
    /// stale are remade. Nothing is written until `persist()`, which the
    /// library calls once it has re-pointed the moved folders' tracks: a move
    /// that failed halfway is then found again at the next open.
    func load() -> [Move] {
        records = (try? Data(contentsOf: file)).flatMap {
            try? JSONDecoder().decode([Record].self, from: $0)
        } ?? []
        var moves: [Move] = []
        for index in records.indices {
            var isStale = false
            guard let url = try? URL(resolvingBookmarkData: records[index].bookmark, options: [],
                                     relativeTo: nil, bookmarkDataIsStale: &isStale)
            else { continue }
            let id = records[index].id
            if url.startAccessingSecurityScopedResource() { open[id] = url }
            let folder = LibraryScanner.normalize(url)
            resolved[id] = folder
            if folder.path != records[index].path {
                moves.append(Move(from: URL(fileURLWithPath: records[index].path, isDirectory: true),
                                  to: folder))
                records[index].path = folder.path
            }
            if isStale, let remade = try? Self.bookmark(for: url) {
                records[index].bookmark = remade
            }
        }
        return moves
    }

    func persist() {
        save()
    }

    var folders: [LinkedFolder] {
        records.map { record in
            let url = resolved[record.id]
            return LinkedFolder(id: record.id,
                                url: url ?? URL(fileURLWithPath: record.path, isDirectory: true),
                                isAvailable: url.map(Self.exists) ?? false)
        }
    }

    /// Links `url`, a folder from the folder picker. `others` are the
    /// library's other roots, which it must not overlap.
    func link(_ url: URL, others: [URL]) throws -> LinkedFolder {
        let accessing = url.startAccessingSecurityScopedResource()
        let folder = LibraryScanner.normalize(url)
        for root in others + records.map({ URL(fileURLWithPath: $0.path, isDirectory: true) })
        where Self.overlaps(folder, root) {
            if accessing { url.stopAccessingSecurityScopedResource() }
            throw LinkError.overlaps(root)
        }
        guard Self.exists(folder), let bookmark = try? Self.bookmark(for: url) else {
            if accessing { url.stopAccessingSecurityScopedResource() }
            throw LinkError.unreadable
        }
        let id = UUID()
        records.append(Record(id: id, bookmark: bookmark, path: folder.path))
        resolved[id] = folder
        if accessing { open[id] = url }
        save()
        return LinkedFolder(id: id, url: folder, isAvailable: true)
    }

    /// Forgets a folder and closes its access. Returns where it was, so its
    /// tracks can be removed.
    func unlink(_ id: UUID) -> URL? {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return nil }
        let record = records.remove(at: index)
        open.removeValue(forKey: id)?.stopAccessingSecurityScopedResource()
        resolved[id] = nil
        save()
        return URL(fileURLWithPath: record.path, isDirectory: true)
    }

    // MARK: - Pieces

    private func save() {
        guard let data = try? JSONEncoder().encode(records) else { return }
        try? data.write(to: file, options: .atomic)
    }

    /// No options: iOS has no security-scope option, and a plain bookmark of
    /// a URL from the folder picker keeps the grant. The same call runs in the
    /// tests on the Mac.
    private static func bookmark(for url: URL) throws -> Data {
        try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    static func exists(_ folder: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    /// The same folder, or one inside the other.
    static func overlaps(_ a: URL, _ b: URL) -> Bool {
        let a = a.standardizedFileURL.path, b = b.standardizedFileURL.path
        return a == b || a.hasPrefix(b.hasSuffix("/") ? b : b + "/")
            || b.hasPrefix(a.hasSuffix("/") ? a : a + "/")
    }
}
