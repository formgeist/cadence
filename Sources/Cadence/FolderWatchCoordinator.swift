import Foundation
import CadenceLibrary

/// Arms every granted folder for automatic rescan and disarms it when the
/// folder is forgotten — PLAN.md §6.
///
/// A burst of FSEvents (a large copy, a tag editor rewriting an album) is
/// debounced — cancel-and-restart a `Task`, the idiom
/// `AppModel.scheduleSearch()` already uses — so it collapses to one
/// `importer.importFolders` call after things go quiet, not one per event.
/// The debounce is shared by all folders, and every folder that changed in
/// the meantime is scanned in that one call: a file moved from one watched
/// folder to another changes both, and only a scan that sees both folders
/// recognises the move and keeps the track's id, likes and playlist places.
///
/// Rescans go through `LibraryImporter.importFolders(_:onFinish:)` rather than
/// the scanner directly, which gets progress tracking, `lastScanned`
/// bookkeeping, error surfacing, and the existing single-in-flight-task guard
/// for free — a watcher-triggered scan can never race a manual ⌘R. If a scan
/// is already running when a debounce fires, the trigger is silently dropped;
/// either another FSEvents callback arrives for that folder later, or the
/// next launch's `rescanStaleFolders` catches it up.
@MainActor
final class FolderWatchCoordinator {
    private let importer: LibraryImporter
    private let bookmarks: SecurityScopedFolders
    private let defaults: UserDefaults

    private var streams: [String: FolderEventStream] = [:]
    private var debounceTask: Task<Void, Never>?
    /// Folders with events not yet scanned, and the latest event id for each.
    private var pending: [String: (url: URL, eventID: FolderEventStream.EventID)] = [:]
    private var lastEventIDs: [String: FolderEventStream.EventID]

    private static let lastEventIDKey = "CadenceFolderEventIDs"
    private static let debounceDelay: Duration = .seconds(2)

    init(importer: LibraryImporter, bookmarks: SecurityScopedFolders,
         defaults: UserDefaults = .standard) {
        self.importer = importer
        self.bookmarks = bookmarks
        self.defaults = defaults
        lastEventIDs = (defaults.dictionary(forKey: Self.lastEventIDKey)
            as? [String: FolderEventStream.EventID]) ?? [:]
        for url in importer.folders { startWatching(url) }
    }

    deinit {
        debounceTask?.cancel()
    }

    func folderAdded(_ url: URL) { startWatching(url) }

    func folderRemoved(_ url: URL) {
        let key = Self.key(for: url)
        streams[key]?.stop()
        streams[key] = nil
        pending[key] = nil
        lastEventIDs[key] = nil
        defaults.set(lastEventIDs, forKey: Self.lastEventIDKey)
    }

    private func startWatching(_ url: URL) {
        let key = Self.key(for: url)
        guard streams[key] == nil else { return }
        // Idempotent — a no-op if restoreAll()/chooseFolder() already opened
        // it. Never released here; teardown only ever happens through
        // SecurityScopedFolders.forget/releaseAll/deinit, exactly as
        // LibraryImporter.chooseFolder() already relies on.
        bookmarks.beginAccess(to: url)

        streams[key] = FolderEventStream(url: url, since: lastEventIDs[key]) { [weak self] eventID in
            self?.scheduleRescan(key: key, url: url, eventID: eventID)
        }
    }

    private func scheduleRescan(key: String, url: URL, eventID: FolderEventStream.EventID) {
        pending[key] = (url, eventID)
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: Self.debounceDelay)
            guard !Task.isCancelled else { return }
            self?.rescanPending()
        }
    }

    /// Scans every folder with events in one pass. A folder's event id is
    /// saved, and the folder leaves `pending`, only once its scan finishes;
    /// one that gained events during the scan stays for the next round.
    private func rescanPending() {
        let batch = pending
        guard !batch.isEmpty else { return }
        let urls = batch.keys.sorted().compactMap { batch[$0]?.url }
        importer.importFolders(urls, userInitiated: false) { [weak self] in
            guard let self else { return }
            for (key, entry) in batch {
                self.lastEventIDs[key] = entry.eventID
                if self.pending[key]?.eventID == entry.eventID { self.pending[key] = nil }
            }
            self.defaults.set(self.lastEventIDs, forKey: Self.lastEventIDKey)
        }
    }

    private static func key(for url: URL) -> String { LibraryScanner.normalize(url).path }
}
