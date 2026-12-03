# Contributing to Cadence

Cadence is a community-run project. Bug reports, fixes, and features are all
welcome. This document covers what you need to build it, the one architectural
rule the codebase is organised around, and how a change gets from your machine
into `main`.

## Building and testing

You need a Mac with the Xcode **Command Line Tools** — a full Xcode install is
not required and the project deliberately has no `.xcodeproj`.

```bash
make run      # launch the app
make test     # run every suite
make ios-check  # build the products cadence-ios uses for the iOS Simulator (needs Xcode)
make app      # assemble a signed, sandboxed Cadence.app
make dmg      # package a release Cadence.app as a drag-to-install disk image
```

`make test` links against `swift-testing`, which ships inside Xcode's toolchain
but not the Command Line Tools SDK — the Makefile passes the linker the path to
`lib_TestingInterop.dylib` so `swift test` works anyway. Run tests through
`make test`, not `swift test` directly, or the link will fail.

The desktop widget (`CadenceWidget`, packed into the app by `make app`) needs
two things the Command Line Tools alone do not give it. Its buttons need App
Intents metadata, which `make app` makes with Xcode's
`appintentsmetadataprocessor`; without Xcode the widget shows but its buttons
do nothing. And it reads what is playing from an App Group named after the
signing team, so a build signed ad-hoc or with the self-signed certificate
below shows the widget empty. An Apple Development certificate gives it both
the team and the data.

Some behaviour only exists with a real bundle identity — Now Playing, media
keys, the app sandbox, security-scoped bookmarks, window restoration. Verify
those with `make app` and the assembled bundle, not `make run`.

### A stable signature for local builds

Without a certificate, `make app` signs ad-hoc. An ad-hoc signature is the hash of the exact
binary, so after every rebuild the keychain treats Cadence as a new app. It asks
for your login password before handing over the Last.fm session key, and it
loses the pairing with another Mac — on either side, since the library server's
TLS key is in the keychain too. "Always Allow" only lasts until the next build.

A real code-signing certificate gives every build the same identity, so
"Always Allow" sticks and pairings survive updates.
[`Scripts/signing-identity.sh`](Scripts/signing-identity.sh) picks one, in this
order:

1. A self-signed certificate named `Cadence Local Signing` (below).
2. An **Apple Development** certificate — you have one if you are signed in to
   Xcode with an Apple ID. Nothing to set up.
3. Ad-hoc, when there is neither.

To make the self-signed certificate instead, once:

1. Open **Keychain Access** (`/System/Library/CoreServices/Applications/`).
2. Choose **Keychain Access → Certificate Assistant → Create a Certificate…**
3. Name it `Cadence Local Signing`, set **Identity Type** to *Self Signed Root*
   and **Certificate Type** to *Code Signing*, then create it.

`make app` and `make dmg` sign with the chosen identity automatically — the
build's first line says which one it used. Pass `SIGN_IDENTITY=-` to force an
ad-hoc build.

The `make` targets that run the unbundled binary — `run`, `scan`, `serve`,
`a11y`, `shots` and `bench` — sign it with the same certificate, through
[`Scripts/run-dev.sh`](Scripts/run-dev.sh). That matters more than it sounds:
the app reads the keychain at launch, so an ad-hoc build of a harness does not
show a prompt you can answer, it stops at one. `make scan` in a script simply
hangs with no output. A bare `swift run Cadence …` is still signed ad-hoc and
can still do that; to pass other arguments, use `Scripts/run-dev.sh …` in its
place.

The first launch after switching prompts once more; choose "Always Allow". A
pairing made by an ad-hoc build cannot be read by the newly signed one, so pair
again once on each Mac; from then on it survives updates. Leave `TEAM_ID`
unset — a self-signed certificate has no team, and the team-prefixed keychain
access group needs a provisioning profile that a local build does not have;
without one the app does not launch. A build signed this way still runs only on
your own Mac.

### Last.fm credentials

`Sources/Cadence/LastFMCredentials.swift` holds a Last.fm API key and shared
secret. It is **git-ignored and generated**: every `make` build target runs
`Scripts/gen-lastfm-credentials.sh` first, which writes an empty stub if the
file is missing. A bare `swift build` skips that — run `make build` once on a
fresh clone, or run the script by hand.

With the fields empty the app builds and runs; the Preferences window shows
scrobbling as unavailable. To work on scrobbling, register an app
([here](https://www.last.fm/api/account/create)) and fill the two fields in;
git ignores the file, so your copy stays local. Official release builds
overwrite it with real values injected from CI secrets.

### Spotify client id

`Sources/Cadence/SpotifyCredentials.swift` holds the Spotify client id that
**File ▸ Import Spotify Playlist…** signs in through. It is git-ignored and
generated the same way, by `Scripts/gen-spotify-credentials.sh`. With the id
empty, the import sheet says the build has no Spotify app.

To work on the importer, create an app in the
[Spotify developer dashboard](https://developer.spotify.com/dashboard), tick
Web API, register the redirect URI `cadence://spotify-callback`, and paste the
client id in. There is no secret: sign-in uses PKCE. Spotify only returns the
tracks of playlists the signed-in user owns or collaborates on, and a
Development Mode app needs its owner on Premium.

## The layering rule

Cadence is eight targets, and the dependency direction is the design:

| Target | May depend on | Contains |
|---|---|---|
| `CadenceCore` | **nothing third-party** | models, protocols, `PlaybackController`, mock engine, preview data |
| `CadenceDesign` | **nothing third-party** | design tokens and the bundled fonts, shared with the iOS app |
| `CadenceLibrary` | GRDB | SQLite store, FTS5 search, FLAC tag reader, import scanner, artwork cache |
| `CadenceAudio` | SFBAudioEngine | decode, gapless, metadata for every non-FLAC format |
| `CadenceServer` | **nothing third-party** | the read-only library server: HTTP parser, OpenSubsonic envelope, endpoints — see [docs/library-server.md](docs/library-server.md) |
| `CadenceRemote` | **nothing third-party** | the client for a paired Mac's server: typed OpenSubsonic calls over a pinned TLS session, pairing, downloads |
| `CadenceLocal` | GRDB, through `CadenceLibrary` | a library on the device: `LocalLibrary` scans a folder and serves it through the same client, with `CadenceServer` answering in process and an AVFoundation tag reader for the formats iOS plays |
| `Cadence` | all of the above except `CadenceLocal` | the app — views, design tokens, snapshot and diagnostic tools |

Two things follow that a change must not break:

- **`CadenceCore` stays free of third-party dependencies.** Previews and design
  prototypes import it directly; a dependency added here forfeits that. The
  `swift-testing` package is the one exception, scoped to the test targets only.
- **Nothing above [`Boundaries.swift`](Sources/CadenceCore/Protocols/Boundaries.swift)
  knows SFBAudioEngine exists.** Audio reaches the rest of the app through
  protocols; only the composition root names the concrete engine, in one line.
  If you find yourself wanting to `import SFBAudioEngine` outside `CadenceAudio`,
  the boundary needs a new protocol method instead.

## Diagnostic tools

The app doubles as its own test harness. These need the unsandboxed build
(`swift run`), since the bundled app can only reach folders granted through the
picker:

```bash
make a11y                          # print the real accessibility tree, flag silent controls
make bench [TRACKS=30000]          # measure the store and scrolling against a synthetic library
make audio-check                   # can a sandboxed build set the output sample rate?
make shots                         # render every screen to Snapshots/ for design review
make scan FOLDER=~/Music/FLAC      # import a folder and print what was found
swift run Cadence --play ~/Music/FLAC/Some/Album   # verify audio and the gapless handshake
```

If your change touches list rendering, run `make bench` before and after and put
the numbers in the PR. If it touches a control, run `make a11y` and check the
control still announces itself. The README's Performance and Accessibility
sections explain what these measure and the ways of measuring them that are
wrong.

## Commits and pull requests

- **Branch off `main`.** Name the branch for the change (`fix-mute-restore`,
  `folder-removal`), not the issue number.
- **Write commit subjects as imperative statements of the change** — "Persist
  the queue and playback position across launches", not "queue persistence" or
  "fixed bug". Keep the subject under ~70 characters; use the body to explain
  *why*, not *what*.
- **Keep a PR to one concern.** Two unrelated fixes are two PRs.
- **Fill in the pull request template.** The test-plan checklist is not
  optional — say what you ran (`make test`, `make bench`, a manual check in the
  running app) and what you saw. If a suite is red on `main` before your change,
  say so.
- **Link the issue** with `Fixes #123` so it closes on merge.
- New behaviour needs a test. Bug fixes need a test that fails without the fix —
  mention that you verified it fails.
- If your change makes a claim in the README wrong, update the README in the
  same PR.

[CI](.github/workflows/ci.yml) runs `swift test` and a release build on every
push and pull request, on a macOS runner with full Xcode. Green CI plus a
maintainer review is the bar for merge; `make test` passing locally is how you
get there without waiting on the runner.

## Good first issues

Issues tagged
[`good first issue`](https://github.com/formgeist/cadence/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22)
are scoped, self-contained, and carry enough context in the issue body to start
without reading the whole codebase. Comment on one to claim it.

## Licence

By contributing you agree that your contributions are licensed under the
[MIT License](LICENSE) that covers the project.
