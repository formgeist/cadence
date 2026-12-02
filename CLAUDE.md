# Working on Cadence

Notes for Claude Code sessions. CONTRIBUTING.md covers the build and the
layout; `docs/library-server.md` records the server's decisions and is kept
up to date with every protocol change.

## Two repositories

The Mac app, the library server and `CadenceRemote` (the client) live here.
The iOS app is `formgeist/cadence-ios`, checked out next to this one at
`../cadence-ios`, and depends on this package by version tag.

A feature that crosses both goes in this order:

1. Change server, client and Mac app here, open the PR, and wait for it to be
   merged. The user merges, squashing.
2. Tag the merge commit with an annotated tag, no GitHub release, in the
   pattern earlier tags use:
   `git tag -a 0.4.3 <merge commit> -m "0.4.3: <what it adds>"`, then
   `git push origin 0.4.3`. Ask before pushing a tag.
3. In cadence-ios, raise `minimumVersion` in `CadenceiOS.xcodeproj/project.pbxproj`,
   run `xcodebuild -resolvePackageDependencies -project CadenceiOS.xcodeproj -scheme CadenceiOS`
   to update `Package.resolved`, build, and push both files to the iOS PR.

To build cadence-ios against unreleased changes here, swap the
`XCRemoteSwiftPackageReference "cadence"` in project.pbxproj for an
`XCLocalSwiftPackageReference` with `relativePath = ../cadence`, and
`git checkout` project.pbxproj and Package.resolved before committing. The
iOS scheme builds Release by default; pass `-configuration Debug` for the dev
bundle (`com.formgeist.cadence.ios.dev`), which keeps its own pairing.

## Extending the sharing protocol

- Cadence's own data rides beside the OpenSubsonic fields under names that
  start with `cadence` (`cadenceFolder`, `cadenceFolderId`,
  `cadenceCoverArt`), so other clients ignore it and still see the protocol's
  shape. A whole new endpoint is `getCadence…` and is advertised in
  `getOpenSubsonicExtensions`.
- Decide what an older Mac does. A field it doesn't send should decode as
  nil and leave the client looking as it did before. A new endpoint answers
  "Unknown endpoint." on an older Mac; the client turns that into
  `RemoteError.newerServerNeeded`.
- Every new kind of id gets a prefix (`pl-`, `pf-`, `ca-`, …) in `WireID` and
  in the id table in `docs/library-server.md`.
- Clients reload when `libraryRevision` moves, which only triggers on tables
  that have revision triggers (`Migrations.sharedTables`, then per-table
  migrations). A table the server starts reading needs a migration adding
  triggers, or edits to it never reach paired devices. Add a case to
  `LibraryRevisionTests`.
- `RemoteLibraryStoreTests` run the real server against a real store, so a
  new shared field gets an end-to-end test there.

## Mac as a client

When the Mac app shows another Mac's library, `AppModel.canEditLibrary` is
false and every write throws `RemoteError.readOnly`. Anything newly shared
needs its edit UI guarded too: context menus return no items, drops are
refused, and empty-state text that invites an edit ("Drag playlists here")
says something neutral instead.

## Testing end to end

`make share-demo LIBRARY=<copy>` serves a copy of the user's real library to
the iOS simulator (see `docs/library-server.md`). Make the copy with
`sqlite3 -readonly <live db> ".backup '<copy>'"` and never point `LIBRARY` at
the live database while Cadence runs; the demo runs migrations on what it
opens. The real library has playlists in a folder ("Artists"), handy for
checking folders. Kill the demo when done.

## GitHub

`cadence` is public; `cadence-ios` is private on a free plan. Neither has
branch protection, required checks or auto-merge set up.

- `cadence` PRs: the user merges. Don't open a PR or push a tag unless asked
  for that change.
- `cadence-ios` PRs: Claude may merge one without asking once it is tagged
  against cadence properly: its `minimumVersion` and `Package.resolved` name
  a released cadence tag that holds every change it needs, and it builds
  against that tag. Squash, as the history does. A PR still waiting on an
  unreleased cadence change is not ready.

`cadence` has a PR template; `cadence-ios` has none and no CI, so build it
locally before pushing or merging.
