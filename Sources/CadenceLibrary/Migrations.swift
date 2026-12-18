import Foundation
import GRDB
import CadenceCore

/// Schema, search index, and the connection pragmas.
///
/// The FTS5 table is standalone rather than an external-content table: its
/// columns are denormalised copies of the ones worth searching, and `upsert`
/// writes both sides explicitly. Triggers would keep them in sync for free, but
/// they hide the write, and an import that silently fails to index is the kind
/// of bug that only shows up as "search returns nothing".
///
/// Each search row is stored under the same rowid as the track it indexes. FTS5
/// cannot index an `UNINDEXED` column, so removing a stale entry by `trackID`
/// scans the entire search table — which made import quadratic: 30,000 tracks
/// spent 72 of their 75 seconds deleting. By rowid it is a direct lookup.
public enum Migrations {

    /// WAL so a long import doesn't block reads, and a busy timeout so a
    /// concurrent reader waits instead of failing.
    public static func configuration() -> Configuration {
        var config = Configuration()
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA journal_mode = WAL")
            try db.execute(sql: "PRAGMA synchronous = NORMAL")
            try db.execute(sql: "PRAGMA foreign_keys = ON")
        }
        config.busyMode = .timeout(5)
        return config
    }

    public static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()

        migrator.registerMigration("v1-tracks") { db in
            try db.create(table: "track") { t in
                t.primaryKey("id", .text)
                // The file path is the natural key for re-import: scanning the
                // same folder twice must update rows, not duplicate them.
                t.column("url", .text).notNull().unique().indexed()
                t.column("bookmark", .blob)

                t.column("title", .text).notNull()
                t.column("artist", .text).notNull()
                t.column("albumArtist", .text).notNull()
                t.column("albumTitle", .text).notNull()
                t.column("composer", .text)
                t.column("genre", .text)
                t.column("year", .integer)

                t.column("trackNumber", .integer)
                t.column("trackCount", .integer)
                t.column("discNumber", .integer)
                t.column("discCount", .integer)

                t.column("duration", .double).notNull()
                t.column("codec", .text).notNull()
                t.column("sampleRate", .double).notNull()
                t.column("bitDepth", .integer)
                t.column("channelCount", .integer).notNull()

                t.column("artworkID", .text)
                t.column("replayGainTrack", .double)
                t.column("replayGainTrackPeak", .double)
                t.column("replayGainAlbum", .double)
                t.column("replayGainAlbumPeak", .double)

                t.column("isCompilation", .boolean).notNull().defaults(to: false)
                t.column("dateAdded", .datetime).notNull()
                t.column("fingerprint", .text)
                t.column("fileSize", .integer).notNull().defaults(to: 0)
            }

            // Album identity is (albumArtist, title, year) — see PLAN.md §7.
            // Grouping and the album screen both hit this.
            try db.create(
                index: "track_on_album",
                on: "track",
                columns: ["albumArtist", "albumTitle", "year"])

            try db.create(index: "track_on_albumArtist", on: "track", columns: ["albumArtist"])
        }

        migrator.registerMigration("v1-search") { db in
            try db.create(virtualTable: "trackSearch", using: FTS5()) { t in
                // Not indexed: carried so a hit can be resolved to a row
                // without a join back through rowid bookkeeping.
                t.column("trackID").notIndexed()
                t.column("title")
                t.column("artist")
                t.column("albumArtist")
                t.column("albumTitle")
                t.column("composer")
                // Diacritics folded, so searching "Halvard As" finds "Halvard Ås".
                t.tokenizer = .unicode61(diacritics: .remove)
            }
        }

        migrator.registerMigration("v1-playlists") { db in
            try db.create(table: "playlist") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("position", .integer).notNull().defaults(to: 0)
            }

            try db.create(table: "playlistItem") { t in
                t.autoIncrementedPrimaryKey("rowid")
                t.column("playlistID", .text)
                    .notNull()
                    .references("playlist", onDelete: .cascade)
                t.column("trackID", .text)
                    .notNull()
                    .references("track", onDelete: .cascade)
                t.column("position", .integer).notNull()
            }

            try db.create(
                index: "playlistItem_on_playlist",
                on: "playlistItem",
                columns: ["playlistID", "position"])
        }

        // Existing databases indexed rows under arbitrary rowids, so the
        // search table is rebuilt once against the new scheme.
        migrator.registerMigration("v2-search-by-rowid") { db in
            try db.execute(sql: "DELETE FROM trackSearch")
            try db.execute(sql: """
                INSERT INTO trackSearch
                    (rowid, trackID, title, artist, albumArtist, albumTitle, composer)
                SELECT rowid, id, title, artist, albumArtist, albumTitle,
                       IFNULL(composer, '')
                FROM track
                """)
        }

        // An artist is an aggregate, not a row, so a picture the user sets for
        // one is stored by the same name `Artist` is identified by. The
        // `artworkID` points into the same content-addressed `DiskArtworkStore`
        // as cover art; `referencedArtworkIDs` unions this column so the pruner
        // never treats a user upload as an orphan.
        migrator.registerMigration("v3-artist-images") { db in
            try db.create(table: "artistImage") { t in
                t.primaryKey("artistName", .text)
                t.column("artworkID", .text).notNull()
            }
        }

        // Average bitrate in kbps. Null on rows imported before this column
        // existed; they show sample rate alone until the file is re-scanned.
        migrator.registerMigration("v4-track-bitrate") { db in
            try db.alter(table: "track") { t in
                t.add(column: "bitRate", .integer)
            }
        }

        // Credits beyond the composer, as a JSON array. Null on rows imported
        // before this column existed; those albums list only their composer
        // until the files are re-scanned.
        migrator.registerMigration("v5-track-credits") { db in
            try db.alter(table: "track") { t in
                t.add(column: "credits", .text)
            }
        }

        // Sidebar folders for playlists. Membership is a nullable column on
        // `playlist` rather than a join table, because a playlist sits in at
        // most one folder. `ON DELETE SET NULL` is what makes deleting a
        // folder move its playlists back to the top level instead of taking
        // them with it — the database keeps that promise, not each caller.
        migrator.registerMigration("v6-playlist-folders") { db in
            try db.create(table: "playlistFolder") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("position", .integer).notNull().defaults(to: 0)
            }
            try db.alter(table: "playlist") { t in
                t.add(column: "folderID", .text)
                    .references("playlistFolder", onDelete: .setNull)
            }
            try db.create(index: "playlist_on_folder", on: "playlist", columns: ["folderID"])
        }

        // Cadence's own listening history. Names rather than track ids, so it
        // survives a rescan or a re-import — see `PlayRecord`.
        migrator.registerMigration("v7-play-log") { db in
            try db.create(table: "playLog") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("playedAt", .double).notNull().indexed()
                t.column("title", .text).notNull()
                t.column("artist", .text).notNull()
                t.column("albumArtist", .text).notNull()
                t.column("albumTitle", .text).notNull()
                t.column("albumYear", .integer)
                t.column("duration", .double).notNull()
            }
        }

        // A cover the user picked for a playlist: an artwork id, null for the
        // default tiled covers. Read by `referencedArtworkIDs`, so the pruner
        // keeps it.
        migrator.registerMigration("v8-playlist-artwork") { db in
            try db.alter(table: "playlist") { t in
                t.add(column: "artworkID", .text)
            }
        }

        // When a playlist was made or last changed, as seconds since 1970. Null
        // on playlists that predate the column: nothing recorded when they were
        // last touched, so they sort as the stalest rather than claiming a date.
        migrator.registerMigration("v9-playlist-updated") { db in
            try db.alter(table: "playlist") { t in
                t.add(column: "updatedAt", .double)
            }
        }

        // Similar-artists answers (Last.fm's then, Deezer's since v20), cached
        // by folded artist name so reopening an artist page does not ask
        // again. The list is a JSON array of `ExternalSimilarArtist`; an empty
        // array is a real answer ("no one like them") and is cached too.
        migrator.registerMigration("v10-similar-artist-cache") { db in
            try db.create(table: "similarArtistCache") { t in
                t.primaryKey("artistKey", .text)
                t.column("fetchedAt", .double).notNull()
                t.column("artists", .text).notNull()
            }
        }

        // The record label, read from LABEL/ORGANIZATION/PUBLISHER or TPUB.
        // Null on rows imported before the column existed, until the files
        // are re-read (Rescan Library, Re-reading Every File).
        migrator.registerMigration("v11-track-label") { db in
            try db.alter(table: "track") { t in
                t.add(column: "label", .text)
            }
        }

        // Catalogs: a named set of rules picking albums out of the library.
        // Only the rules are stored — the albums are worked out from the
        // library every load, so a catalog stays current as files come and
        // go. The rules are a JSON `Catalog.Definition`.
        migrator.registerMigration("v12-catalogs") { db in
            try db.create(table: "catalog") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("definition", .text).notNull()
                t.column("createdAt", .double).notNull()
                t.column("updatedAt", .double).notNull()
            }
        }

        // Liked Songs: one row per liked track, with when it was liked so the
        // list reads newest first. By track id with a cascade, the same as
        // `playlistItem`: a track removed from the library leaves Liked Songs
        // with it, while a rescan — which keeps ids — leaves likes alone.
        migrator.registerMigration("v13-liked-tracks") { db in
            try db.create(table: "likedTrack") { t in
                t.primaryKey("trackID", .text)
                    .references("track", onDelete: .cascade)
                t.column("likedAt", .double).notNull().indexed()
            }
        }

        // Memories: short notes against a record or a song on it. Keyed by
        // names, not ids, like `playLog` — a note has to outlive a rescan, a
        // moved folder, even the record leaving the library and coming back.
        // `trackTitle` and `trackArtist` are null for a note on the record.
        migrator.registerMigration("v14-memories") { db in
            try db.create(table: "memory") { t in
                t.primaryKey("id", .text)
                t.column("albumArtist", .text).notNull()
                t.column("albumTitle", .text).notNull()
                t.column("albumYear", .integer)
                t.column("trackTitle", .text)
                t.column("trackArtist", .text)
                t.column("text", .text).notNull()
                t.column("createdAt", .double).notNull()
                t.column("updatedAt", .double).notNull()
            }
            try db.create(index: "memory_on_album", on: "memory",
                          columns: ["albumArtist", "albumTitle", "albumYear"])
        }

        // Opaque ids for albums and artists, which are aggregates with no row
        // of their own — see `StableID`. The id is a digest of the identity,
        // so it cannot be turned back into one; these tables are that way
        // back, for a server handed an id by a client.
        //
        // Rows are added on upsert and never removed: an id whose album has
        // left the library resolves to a key that matches no tracks, which
        // reads as "not found", and it resolves again if the album returns.
        migrator.registerMigration("v15-stable-ids") { db in
            try db.create(table: "albumIdentity") { t in
                t.primaryKey("id", .text)
                t.column("albumArtist", .text).notNull()
                t.column("albumTitle", .text).notNull()
                t.column("year", .integer)
            }
            try db.create(table: "artistIdentity") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
            }
            let rows = try Row.fetchAll(db, sql: """
                SELECT DISTINCT albumArtist, albumTitle, year FROM track
                """)
            for row in rows {
                try recordIdentity(
                    of: Album.Key(albumArtist: row["albumArtist"],
                                  title: row["albumTitle"],
                                  year: row["year"]),
                    in: db)
            }
        }

        // A number that goes up whenever what the library server shares
        // changes: songs, playlists and their contents, and likes. A paired
        // device asks for it and reloads when it has moved.
        //
        // Triggers rather than a bump in each write method, so no writer can
        // forget it: the scanner, the app and agents all write through
        // different paths, and some through separate connections.
        migrator.registerMigration("v16-library-revision") { db in
            try db.execute(sql: """
                CREATE TABLE libraryRevision (
                    id INTEGER PRIMARY KEY CHECK (id = 1),
                    value INTEGER NOT NULL)
                """)
            try db.execute(sql: "INSERT INTO libraryRevision (id, value) VALUES (1, 0)")
            for table in Migrations.sharedTables {
                for event in ["INSERT", "UPDATE", "DELETE"] {
                    try db.execute(sql: """
                        CREATE TRIGGER \(table)_\(event.lowercased())_revision
                        AFTER \(event) ON \(table)
                        BEGIN
                            UPDATE libraryRevision SET value = value + 1 WHERE id = 1;
                        END
                        """)
                }
            }
        }

        // Artist pictures found on disk — an `artist.jpg` in the artist's
        // folder — kept apart from `artistImage` so a rescan can rewrite them
        // freely without ever touching a picture the user chose. Keyed by the
        // image's path: one artist can have a folder in more than one watched
        // root, and a scan only replaces the rows under the root it scanned.
        // `fingerprint` (size and mtime) lets a rescan skip re-reading an image
        // that has not changed. Triggers as in v16, so a paired device sees a
        // new picture without anything else in the library changing.
        migrator.registerMigration("v17-folder-artist-images") { db in
            try db.create(table: "folderArtistImage") { t in
                t.primaryKey("path", .text)
                t.column("artistName", .text).notNull()
                t.column("artworkID", .text).notNull()
                t.column("fingerprint", .text).notNull()
            }
            for event in ["INSERT", "UPDATE", "DELETE"] {
                try db.execute(sql: """
                    CREATE TRIGGER folderArtistImage_\(event.lowercased())_revision
                    AFTER \(event) ON folderArtistImage
                    BEGIN
                        UPDATE libraryRevision SET value = value + 1 WHERE id = 1;
                    END
                    """)
            }
        }

        // Playlist folders are shared with paired devices too, so making,
        // renaming or deleting one moves the revision like a playlist edit.
        // Filing a playlist already did, through the playlist table.
        migrator.registerMigration("v18-playlist-folder-revision") { db in
            for event in ["INSERT", "UPDATE", "DELETE"] {
                try db.execute(sql: """
                    CREATE TRIGGER playlistFolder_\(event.lowercased())_revision
                    AFTER \(event) ON playlistFolder
                    BEGIN
                        UPDATE libraryRevision SET value = value + 1 WHERE id = 1;
                    END
                    """)
            }
        }

        // Catalogs are shared too (`getCadenceCatalogs`), so making,
        // changing or deleting one moves the revision, and a paired device
        // sees the new rules' albums without anything else changing.
        migrator.registerMigration("v19-catalog-revision") { db in
            for event in ["INSERT", "UPDATE", "DELETE"] {
                try db.execute(sql: """
                    CREATE TRIGGER catalog_\(event.lowercased())_revision
                    AFTER \(event) ON catalog
                    BEGIN
                        UPDATE libraryRevision SET value = value + 1 WHERE id = 1;
                    END
                    """)
            }
        }

        // Similar artists now come from Deezer. The answers cached from
        // Last.fm would otherwise be shown as Deezer's for up to 30 days, so
        // they go, and each artist is asked afresh when its page next opens.
        migrator.registerMigration("v20-similar-artists-from-deezer") { db in
            try db.execute(sql: "DELETE FROM similarArtistCache")
        }

        // Memories are shared too (`getCadenceMemories`) and can be edited
        // from a paired device, so a memory edit moves the revision and the
        // other devices see it.
        migrator.registerMigration("v21-memory-revision") { db in
            for event in ["INSERT", "UPDATE", "DELETE"] {
                try db.execute(sql: """
                    CREATE TRIGGER memory_\(event.lowercased())_revision
                    AFTER \(event) ON memory
                    BEGIN
                        UPDATE libraryRevision SET value = value + 1 WHERE id = 1;
                    END
                    """)
            }
        }

        // The edits paired devices have sent, by the id each device gave its
        // edit, with the answer the device was sent. A device that never
        // heard the answer sends the edit again, and gets the same answer
        // back without the edit being made twice. Rows older than 30 days
        // are pruned as new ones arrive. Not shared, so no revision trigger.
        migrator.registerMigration("v22-applied-edits") { db in
            try db.create(table: "appliedEdit") { t in
                t.column("device", .text).notNull()
                t.column("id", .text).notNull()
                t.column("answer", .text).notNull()
                t.column("appliedAt", .double).notNull()
                t.primaryKey(["device", "id"])
            }
            try db.create(index: "appliedEdit_on_appliedAt", on: "appliedEdit", columns: ["appliedAt"])
        }

        // Lyrics: the `.lrc` or `.txt` the scanner found beside a song's audio
        // file, kept as text so the player and paired devices read it without
        // touching the disk. Keyed by the audio file's URL, as
        // `folderArtistImage` is keyed by its path, and for the same reasons:
        // a scan replaces only the rows under the root it scanned, and
        // `fingerprint` (size and mtime of the sidecar) spares an idle rescan
        // from re-reading it. Not a foreign key: the row outlives a track
        // that is re-imported at the same path.
        // Shared (`getLyricsBySongId`), so it moves the revision.
        migrator.registerMigration("v23-track-lyrics") { db in
            try db.create(table: "trackLyrics") { t in
                t.primaryKey("trackURL", .text)
                t.column("kind", .text).notNull()
                t.column("text", .text).notNull()
                t.column("fingerprint", .text).notNull()
            }
            for event in ["INSERT", "UPDATE", "DELETE"] {
                try db.execute(sql: """
                    CREATE TRIGGER trackLyrics_\(event.lowercased())_revision
                    AFTER \(event) ON trackLyrics
                    BEGIN
                        UPDATE libraryRevision SET value = value + 1 WHERE id = 1;
                    END
                    """)
            }
        }

        // Album histories: the `history.md` the scanner found in an album's
        // folder, kept as text so the album page and paired devices read it
        // without touching the disk. Keyed by the file's path, as
        // `folderArtistImage` is, and for the same reasons: a scan replaces
        // only the rows under the root it scanned, and `fingerprint` (size
        // and mtime) spares an idle rescan from re-reading the file. The
        // album is named, not referenced, so the row outlives a rescan.
        // Shared (`getCadenceAlbumHistory`), so it moves the revision.
        migrator.registerMigration("v24-album-history") { db in
            try db.create(table: "albumHistory") { t in
                t.primaryKey("path", .text)
                t.column("albumArtist", .text).notNull()
                t.column("albumTitle", .text).notNull()
                t.column("albumYear", .integer)
                t.column("text", .text).notNull()
                t.column("fingerprint", .text).notNull()
                t.column("updatedAt", .double).notNull()
            }
            try db.create(index: "albumHistory_on_album", on: "albumHistory",
                          columns: ["albumArtist", "albumTitle", "albumYear"])
            for event in ["INSERT", "UPDATE", "DELETE"] {
                try db.execute(sql: """
                    CREATE TRIGGER albumHistory_\(event.lowercased())_revision
                    AFTER \(event) ON albumHistory
                    BEGIN
                        UPDATE libraryRevision SET value = value + 1 WHERE id = 1;
                    END
                    """)
            }
        }

        return migrator
    }

    /// The tables whose changes move `libraryRevision`: the ones the library
    /// server reads from.
    static let sharedTables = ["track", "playlist", "playlistItem", "likedTrack"]

    /// Files the ids of one album and its artist. `INSERT OR IGNORE`, because
    /// every track of an album arrives with the same key.
    static func recordIdentity(of key: Album.Key, in db: Database) throws {
        try db.execute(sql: """
            INSERT OR IGNORE INTO albumIdentity (id, albumArtist, albumTitle, year)
            VALUES (?, ?, ?, ?)
            """, arguments: [StableID.album(key), key.albumArtist, key.title, key.year])
        try db.execute(sql: """
            INSERT OR IGNORE INTO artistIdentity (id, name) VALUES (?, ?)
            """, arguments: [StableID.artist(named: key.albumArtist), key.albumArtist])
    }
}
