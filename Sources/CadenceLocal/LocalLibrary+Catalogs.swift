import Foundation
import CadenceCore
import CadenceLibrary
import CadenceServer

/// Catalogs, for the library on this device.
///
/// As with playlists, the screens hold the ids on the wire (`ca-…`), and the
/// app edits the store directly through these. The sharing protocol sends a
/// catalog's summary but not its rules, so the editor reads the catalog from
/// here, not through the client.
extension LocalLibrary {

    /// What a catalog editor needs besides the catalog: values to suggest,
    /// the playlists a Playlist rule can name, and the albums to count
    /// matches against while the rules are changed.
    public struct CatalogEditorData: Sendable {
        /// Values per field, as `Catalog.suggestions` gives them.
        public let suggestions: [CatalogRule.Field: [String]]
        /// Every playlist, A–Z.
        public let playlists: [Playlist]
        /// `New Catalog`, or the next free number after it.
        public let suggestedName: String
        public let context: Catalog.Context
        let albums: [Album]

        /// Worked out from a whole library: this device's, or a paired Mac's
        /// as `RemoteLibraryStore` lists it.
        public init(albums: [Album], artists: [Artist], playlists: [Playlist], catalogs: [Catalog]) {
            suggestions = Catalog.suggestions(albums: albums, artists: artists,
                                              genres: Genre.grouped(from: albums).genres)
            self.playlists = playlists.sorted {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            suggestedName = Catalog.suggestedName(taken: catalogs.map(\.name))
            context = Catalog.Context(playlists: playlists)
            self.albums = albums
        }

        public func values(for field: CatalogRule.Field) -> [String] {
            suggestions[field] ?? []
        }

        /// How many albums fit, counting only complete rules, as a saved
        /// catalog would.
        public func matchCount(_ definition: Catalog.Definition, now: Date = Date()) -> Int {
            albums.reduce(0) { $0 + (definition.matches($1, now: now, context: context) ? 1 : 0) }
        }
    }

    /// Reads what the editor offers. Worked out from the whole library, so
    /// read once when the editor opens, not on every change.
    public func catalogEditor() async throws -> CatalogEditorData {
        async let albums = store.albums()
        async let artists = store.artists()
        async let playlists = store.playlists()
        async let catalogs = store.catalogs()
        let (allAlbums, allArtists, allPlaylists, allCatalogs) =
            try await (albums, artists, playlists, catalogs)
        return CatalogEditorData(albums: allAlbums, artists: allArtists,
                                 playlists: allPlaylists, catalogs: allCatalogs)
    }

    /// The catalog with this id, rules and all.
    public func catalog(_ id: String) async throws -> Catalog {
        let uuid = try catalogID(id)
        guard let catalog = try await store.catalogs().first(where: { $0.id == uuid }) else {
            throw EditError.unknownID(id)
        }
        return catalog
    }

    /// Creates a catalog when `id` is nil, or replaces the rules and name of
    /// the one with that id, and returns its id.
    ///
    /// Rules still being filled in are dropped on the way in, as on the Mac,
    /// so what is stored is what the summary line says. A blank name keeps
    /// the one there was, or for a new catalog takes the suggested one.
    @discardableResult
    public func saveCatalog(_ id: String?, name: String,
                            definition: Catalog.Definition) async throws -> String {
        var definition = definition
        definition.rules = definition.completeRules
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let saved: Catalog
        if let id {
            var existing = try await catalog(id)
            if !trimmed.isEmpty { existing.name = trimmed }
            existing.definition = definition
            existing.updatedAt = Date()
            saved = existing
        } else {
            let name = trimmed.isEmpty
                ? Catalog.suggestedName(taken: try await store.catalogs().map(\.name))
                : trimmed
            saved = Catalog(name: name, definition: definition)
        }
        try await store.saveCatalog(saved)
        return WireID.catalog(saved.id)
    }

    public func deleteCatalog(_ id: String) async throws {
        try await store.deleteCatalog(try catalogID(id))
    }

    private func catalogID(_ wire: String) throws -> Catalog.ID {
        guard let id = WireID.catalog(from: wire) else { throw EditError.unknownID(wire) }
        return id
    }
}
