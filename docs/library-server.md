# Library server

The `CadenceServer` target is an HTTP server that lets a paired Cadence
client browse and stream this Mac's library, and, when the user allows it,
change its playlists, likes, memories and catalogs. It speaks the
[OpenSubsonic](https://opensubsonic.netlify.app) API. This note records the
decisions behind it; the code comments carry the detail.

Status: Phases 3 and 4 of the build plan are built. Every
endpoint the plan lists is built, and the app can start the server:
Preferences has a Sharing section with the switch, the pairing code and the
paired devices. Phase 4 is built: `CadenceRemote`, the client the iOS app
uses, is described under [The client](#the-client).

| Built |
|---|
| HTTP request parser |
| OpenSubsonic response envelope and error codes |
| Per-device API keys, stored hashed, revocable; pairing by QR token, or through an already paired device (`getCadenceDeviceClaim`); rate and stream limits |
| Self-signed certificate, keychain identity, TLS 1.3 listener, Bonjour |
| Sharing in Preferences: switch, QR code, paired devices, title-bar indicator |
| `ping`, `getOpenSubsonicExtensions` |
| `getMusicFolders`, `getArtists`, `getArtist`, `getAlbum`, `getAlbumList2`, `getSong`, `getLyricsBySongId`, `search3` |
| `stream`, `download`, `getCoverArt` |
| `getPlaylists`, `getPlaylist`, `getStarred2` |
| Debug-only loopback listener, `make serve` |
| [`SECURITY.md`](../SECURITY.md): threat model and private reporting |

## Running it

`make serve` starts the server on 127.0.0.1, on a port the system picks, and
prints the address. It exists in debug builds only.

The API key is read from the environment variable `CADENCE_DEV_API_KEY` and
must be at least 32 characters. It is never printed. Set one for the shell
session, start the server, and call it from a second terminal that has the
same variable:

```bash
export CADENCE_DEV_API_KEY="$(uuidgen)$(uuidgen)"
```

```bash
make serve
```

```bash
curl "http://127.0.0.1:PORT/rest/ping?apiKey=$CADENCE_DEV_API_KEY"
```

By default it serves the app's real library. `make serve LIBRARY=/path/to.sqlite`
serves another, such as one written by `make scan … LIBRARY=…`.

Like the other harnesses, `--serve` launches the app binary, which reads the
keychain at launch. `make serve` signs the binary with the local signing
certificate when you have one, so that read does not stop at a prompt after
every rebuild. Without the certificate it can: the server then prints nothing
and appears to hang. CONTRIBUTING.md, "A stable signature for local builds",
says how to make the certificate.

### The sharing demo, for the iPhone app

`make share-demo` runs the real sharing server: TLS, the pairing endpoint and
paired-device keys, the same `LiveSharingBackend` the "Share library" switch
starts. It exists in debug builds only. It keeps a pairing code open and
prints its link whenever a new one opens, once for the simulator (host
127.0.0.1) and once for a phone on the same network:

```bash
make share-demo
```

```bash
xcrun simctl openurl booted 'cadence://pair?v=1&host=127.0.0.1&port=4534&…'
```

It cannot disturb real sharing. It has its own keychain key and certificate,
its own paired-devices file (both in `Application Support/Cadence/share-demo`)
and its own port, 4534, so it runs beside the app's sharing on 4533. A device
paired with the demo is not paired with the app. The identity and devices are
kept between runs, so a simulator stays paired; `make share-demo RESET=1`
forgets them first. `LIBRARY=…` serves another database, as with `make serve`.

## Shape

```
socket ──▶ HTTPListener ──▶ HTTPRequestParser ──▶ LibraryServer ──▶ HTTPResponse ──▶ socket
```

`LibraryServer` takes a parsed request and returns a response. It knows
nothing about sockets, so every endpoint is tested by calling it directly.
`HTTPListener` is the only part that touches the network.

## Decisions

**No dependency.** The listener is Network.framework, and the HTTP parser is
ours.

**The library has one narrow write path, closed by default.** Everything
under `/rest/` is reached with `GET` or `HEAD` only, and the router refuses
`POST` there, except on one exact path, `/rest/applyCadenceEdits`, which takes
`POST` and nothing else. That route changes playlists, folders, likes,
memories and catalogs, and only for a device the user has allowed to edit;
a newly paired device may not. It is described under "Edits from paired
devices". No other endpoint changes anything, and a test asserts that the
Subsonic API's write endpoints (`createPlaylist`, `star` and the rest) are not
routed. The other request that changes anything is `POST /pair`, described
under Pairing, which can add a paired device and nothing else.

**One request per connection.** Every response carries `Connection: close`.
This removes pipelining and any question of where one request ends and the
next begins. It costs a TCP and, later, a TLS handshake per request. If
browsing proves slow in Phase 4, keep-alive is the first thing to revisit.

**JSON only.** The protocol's default response format is XML. Cadence's own
clients ask for JSON, and they are the only supported clients, so the server
always answers in JSON whatever `f` says.

**Protocol errors are HTTP 200.** As the Subsonic API specifies, a failure is
a normal response with `"status": "failed"` and an `error` object. HTTP error
statuses are used only where the request never reached an endpoint: a
malformed request, a method other than `GET` or `HEAD`, or an unknown path.

**API keys are the only way in,** with one exception: a download token,
for `download` alone (below). The server advertises OpenSubsonic's
`apiKeyAuthentication` extension, and Cadence's own `cadenceDownloadTokens`
and `cadenceCatalogs`.

| Request carries | Answer |
|---|---|
| A valid `apiKey` | The endpoint's response |
| `download` with a valid `token` for that `id`, and no key | The file |
| `download` with a wrong, expired or revoked device's `token` | Error 50 |
| No key, or a wrong one | Error 44, the same bytes for both |
| A user name, password or token, and no key | Error 42 (mechanism not supported) |
| A key together with a user name | Error 43 (conflicting mechanisms) |

A user name and password are refused as a mechanism and never checked, so
there is no password to guess. `getOpenSubsonicExtensions` is the one endpoint
that needs no key, as the extension requires: it is how a client learns which
mechanisms exist.

**Download tokens keep the key out of background downloads.** The iOS app
downloads albums to keep with a background `URLSession`, whose requests the
system stores outside the app until they finish. The key must not be in
them. `getDownloadToken?id=<song>` (with the key) answers
`{"downloadToken": {"token": "…", "expires": "<ISO 8601>"}}`, and
`download?id=<song>&token=<token>` then works without the key. A token is
`v1.<device>.<expiry>.<HMAC-SHA256>` over the device, the song and the expiry:

- one song, one device, six hours (`Configuration.downloadTokenLifetime`);
- refused once the device is revoked, checked on every use;
- refused everywhere but `download`, `stream` included;
- stateless: the secret is made at launch and kept in memory, so quitting
  Cadence ends every token. The app asks for new ones (`needsToken`) when it
  next runs;
- a wrong token counts towards the failed sign-in limit, like a wrong key.

The tests are `DownloadTokenTests` (minting, expiry, tampering) and
`DownloadTokenServerTests` (each refusal above, revocation, throttling).

**Keys are compared by digest.** The server holds a SHA-256 of each key, never
the key.

## Paired devices

`PairedDeviceStore` holds the devices that may read the library and is the
only place a key is checked. Pairing, below, is what adds a device to it.
Nothing in the app opens pairing yet, and the debug harness still uses one
fixed key.

**One key per device.** Pairing mints 256 random bits from the system
generator, as 43 characters of URL-safe base64. The key is returned once, to
be handed to the device, and is not kept on the Mac.

**Stored hashed.** For each device the store keeps an id, a name, the date it
was paired, when it was last seen, and the SHA-256 of its key. A plain SHA-256
is enough, where it would not be for a password, because the key is random:
there is nothing to guess faster than trying keys.

**Revoking is immediate.** Every request asks the store, which answers from
memory, and a revoked device is gone from that memory before `revoke` returns.
There is no cache of earlier answers for a revoked key to survive in.

**One file, owner-readable only.** `paired-devices.json` in the app's
Application Support folder, mode 0600, written to a new file and moved into
place so it is never half-written. It is kept apart from the library database:
resetting a library should not unpair every phone.

**Limits.** At most 32 devices. A device's name comes from the network, so it
is cut to 64 characters and stripped of control characters before it is kept.

**A file the app cannot read is refused, not replaced.** The store fails to
open and leaves the file as it is. No device is accepted in that state.

**"Last seen" is written at most once a minute.** It is exact in memory and
approximate on disk.

Known gap: if the file cannot be rewritten when a device is revoked, the
device is refused for the rest of that run but is still in the file, and would
be accepted again after a relaunch. `revoke` reports the failure so the app
can say so.

**A Cadence protocol version rides in every response.** Beside the Subsonic
API `version`, the envelope carries `cadenceProtocolVersion` (currently 1) and
`serverVersion`. A client compares the protocol number at connect time, so a
mismatched app and server fail with a clear message.

**Paths are matched, never interpreted.** A request path is compared against
the route table and used for nothing else. No part of a request is ever joined
to a directory. Files will be reached only through library ids.

**No plain HTTP in a release build.** The only public way to create a listener
is `HTTPListener.loopback`, which binds to 127.0.0.1 and is compiled in debug
builds only. A release build of `CadenceServer` contains no code that can
start a listener; Phase 3 adds the TLS one. (Later: `HTTPListener.mcp`, a
loopback-only plain-HTTP listener for the MCP endpoint, which takes an
`MCPServer` rather than a handler and so can never serve the library.)

## Pairing

A new device gets its key by pairing. The Mac shows a six-digit code; the
device sends it back and is given a key.

```
POST /pair
Content-Type: application/json

{"code": "482915", "name": "Casper's iPhone"}
```

On success, 200 with the key. This is the only time the key is sent:

```
{"apiKey": "…", "deviceId": "…", "serverVersion": "…", "cadenceProtocolVersion": 1}
```

On any failure, 403 with `{"error": "pairing_failed"}`.

`/pair` is not part of the OpenSubsonic API and sits outside `/rest/` to say
so. It is the one request a device may make without a key, since getting a
key is its purpose, and the one request that changes anything.

**What makes six digits safe.** A person has to type the code, so it is
short. Everything around it does the work:

| Rule | Value |
|---|---|
| Pairing is open only while the user has a code on screen | Otherwise every request is refused |
| A code works once | Including when requests arrive with it together: one pairs, the rest are refused |
| A code expires | After 5 minutes |
| A code allows a few attempts | 5; the fifth wrong one cancels it |
| Every refusal is the same | Wrong, expired, used and "not open" are one identical response |

A stranger on the network therefore has five chances in a million per code
the user chooses to show. The cost of the attempt limit is that the same
stranger can spoil a code by guessing five times; the user asks for another.

**The request must be exactly JSON.** Any other content type is 415. A web
page cannot send `application/json` to another origin without the browser
asking the server first, and this server never agrees, so a page the user
happens to have open cannot pair on their behalf. A body that is not a valid
pairing request is 400 and is not counted as an attempt.

**The device's name is cleaned** before it is kept, as described under
Paired devices.

**Pairing must not ship before TLS.** Over plain HTTP the code and the key
both cross the network in the clear. That is acceptable only on the debug
loopback listener, which is the only listener that exists today.

**Two secrets, for two ways of pairing.** Opening pairing makes both, with
one lifetime and one shared attempt limit:

| Secret | Form | Who sends it | Sent as |
|---|---|---|---|
| Token | 256 random bits, 43 characters | A device that scanned the QR code | `{"token": "…", "name": "…"}` |
| Code | Six digits | A device whose user typed it | `{"code": "…", "name": "…"}` |

A request carries exactly one of the two.

**Pairing by QR code is safe as it stands.** The QR code holds a
`PairingPayload` (in CadenceCore, shared with the iOS app):

```
cadence://pair?v=1&host=studio-mac.local&port=4533&fp=<fingerprint>&token=<token>&name=Studio%20Mac
```

The phone connects to `host`, checks that the server's certificate has the
fingerprint `fp`, and only then sends the token. Something answering in the
Mac's place cannot present that certificate, so it never sees the token. The
payload parser is strict, because a QR code is outside input: every field
once, known fields only, and a host that can only be a host. A code from a
newer version is reported as such, apart from every other error, so the app
can say "update needed". An IPv6 host is written bare; a client must add the
brackets when it builds a URL from it.

**Typed codes are switched off, and must stay off for now.** A device whose
user types six digits has no fingerprint to check the server against. On a
hostile network, something answering in the Mac's place could collect the
digits and pair itself with the real Mac. So `PairingSession` refuses the
digits unless it is created with `allowsTypedCode: true`, which nothing in the
app does. With it off, the right digits are refused and do not count as an
attempt.

The token and the digits are deliberately different secrets. If the QR code
carried the digits, the server could not tell a device that had verified the
certificate from one that had been tricked into revealing the digits.

**The first release pairs by QR code only. Decided 2026-11-13.** Typed codes
stay switched off, and the iOS design's "Enter code" screen goes unused. The
phone needs camera permission to pair.

The earlier decision was a confirmation on the Mac: both screens show the
same short number and the user confirms. Designing it showed that a number
the Mac simply sends is not enough, because whatever sits in the middle can
alter it in transit and search for a value that makes the two screens agree.
Doing it soundly takes a commit-and-reveal exchange, three requests in place
of one, in which each side fixes its random value before seeing the other's.
That is a small cryptographic protocol of our own. It can be added later
without changing QR pairing, as a project of its own with a review.

## The certificate

The server will present a certificate the Mac makes for itself, and a paired
device trusts it by pinning: it learns the certificate's SHA-256 fingerprint
at pairing and from then on accepts that exact certificate and no other.
`SelfSignedCertificate` builds it.

**Why make our own.** No certificate authority vouches for a name like
`studio-mac.local`, and the plan rules out anything that needs one. Apple's
frameworks can generate a key and sign with it but have no public way to build
a certificate, so this is a small DER encoder for one shape of certificate:
X.509 version 3, a P-256 key, ECDSA with SHA-256. It only encodes, and only
values it constructs itself; it never reads bytes from the network.

**What is in it.** A random 16-byte serial, a common name for people to read,
the public key, and three extensions: not a certificate authority, usable for
digital signatures, usable as a TLS server. Nothing private goes in the name.

**It lasts ten years, deliberately.** A pinned certificate is trusted for
being the one that was shown, not for being in date. One that expired would
silently unpair every device.

Ten years is more than the 825 days Apple's TLS server policy allows, so the
system's default evaluation rejects it, for that reason alone. Tests pin this
down both ways: with an 800-day lifetime the certificate passes Apple's
strict TLS server evaluation in full, and at ten years the lifetime is the
only objection. This is expected. A Cadence client never asks the system
whether to trust the server; it compares the fingerprint. The consequence for
Phase 4: the client must make that comparison in its trust handler and must
not fall back to default evaluation.

**The fingerprint** is the SHA-256 of the certificate's DER bytes, in
lowercase hex.

## The identity and the TLS listener

`ServerIdentityStore` keeps the key and the certificate, and
`HTTPListener.tls` serves with them. Nothing in the app starts the TLS
listener yet; that comes with the "Share library" switch.

**The private key lives in the keychain and nowhere else.** It is generated
there and found by a tag of its own. Nothing in Cadence reads its bytes: the
TLS stack asks the keychain to sign with it.

**"Not exportable" holds on macOS 26, and not before.** The key is created
with the not-extractable attribute. macOS 26 enforces it. macOS 15, which CI
runs, ignores it for a key made this way in the login keychain: the app that
made the key can read it back out. This was found by CI, not by reasoning.
What still holds on every system: the key is never in a file, and the
keychain asks the user before letting any other program use it. What is lost
before macOS 26 is one layer of defence: a Cadence that had itself been taken
over could export the key, where on macOS 26 it could only sign with it. A
test records both behaviours, and fails if either changes. Closing the gap on
older systems would mean the data-protection keychain or the Secure Enclave,
both of which need a signing team that community builds do not have.

**The certificate lives in a file**, `server-certificate.der` in Application
Support. It is public: the server hands it to anyone who connects. It is kept
in a file and not beside the key because a keychain search matches
certificates and identities by label loosely. The first version of this
looked the identity up by label and was handed a different identity
altogether; a path cannot do that.

**The identity is made once.** Every paired device has pinned it, and a new
one unpairs them all. `loadOrCreate` creates only when there is no complete
identity to load. A certificate whose key is missing, or a file that is not a
certificate, counts as none and is replaced. `reset` removes both halves and
goes with unpairing every device.

**TLS 1.3 only.** Both ends are Cadence on current systems, so there is no
older client to allow for. A test reads the negotiated version.

**A release build has this listener for the library and no other.** The
plain-HTTP `loopback` listener is still compiled into debug builds only. The
one plain-HTTP listener in a release build, `HTTPListener.mcp`, binds to
127.0.0.1 and serves `MCPServer` alone.

**What a client must do** is shown by the tests, which connect with
`URLSession` the way the iOS app will:

| Client | Result |
|---|---|
| Pins the server's fingerprint | Connects |
| Pins a different fingerprint | Refuses the server |
| Does not pin, and relies on default evaluation | Refuses the server |
| Speaks plain HTTP to the TLS port | Gets nothing |

The third row is the ten-year lifetime at work: a client that forgets to pin
fails to connect, loudly, and cannot be fooled quietly.

**Known limits.** Keychain access is serialised inside the store, because two
identities being made at the same moment made key generation fail. The tests
make real keys in the user's login keychain, under tags of their own, and
delete them; an interrupted test run can leave one behind.

## Pairing a second device from a paired one

An Apple TV has no camera, so it cannot scan the Mac's QR code, and typed
codes stay off. Instead the TV shows a QR code of its own and a device that
is already paired scans it and vouches for it. Extension
`cadenceDeviceClaims`, version 1. Decided 2026-12-22.

**Three parties, one secret.** The TV makes a 256-bit secret `S` (43
characters of URL-safe base64) and shows it with the name it wants, as a
`DeviceClaim` (in CadenceCore):

```
cadence://claim?v=1&secret=<S>&name=Living%20Room
```

**The user approves on the Mac.** A paired device alone cannot add another:
every claim waits for a yes from the person at the Mac (decided 2026-12-22,
after the open question under "What this does not do" below). Nothing about
a claim works until then.

**1. The paired device vouches.** `getCadenceDeviceClaim?secret=<S>&name=<name>`,
with its API key, like any other endpoint. Any paired device may, edit
permission or not. The Mac keeps the claim in memory only, for 5 minutes, and
answers `{"cadenceDeviceClaim": {"claim": "<id>", "expires": "<ISO 8601>"}}`.
`id` is the lowercase hex SHA-256 of `"cadence-claim/1/id\0" + S`: it names the
claim without revealing `S`. No device exists yet. A claim that is not a
secret, or a ninth claim while eight wait, is refused with error 10 and
counts as a failed attempt for the throttle. Vouching again for the same
secret changes nothing and asks nothing more. As soon as the claim is held
the Mac asks its user: *Let “Living Room” use your library? “Casper's iPhone”
asked to add it.* It names the new device and the device that vouched, both
cleaned as any device name is. The default button is Don't Allow, so Return
alone never lets a device in. The user has 60 seconds; a No, or no answer,
drops the claim, and the question is taken away. `DeviceClaims` is built with
the question as a required argument, so a server cannot be made that skips
it, and the Mac app answers No when nothing is there to ask. It is a `GET`, as
`getDownloadToken` is: it changes nothing that is kept on disk.

**2. The TV finds the Mac** by Bonjour (`_cadence._tcp`) and connects,
accepting whatever certificate it is shown and noting its fingerprint `F`
(SHA-256 of the DER, lowercase hex). It has nothing to check it against yet,
so it sends nothing secret:

```
POST /pair/claim/proof
Content-Type: application/json

{"claim": "<id>", "nonce": "<16–64 random bytes, base64url>"}
```

While the user has not answered, the Mac answers 202
`{"status": "awaiting_approval"}`, which is not counted as a failure, and the
TV asks again every couple of seconds (`RemoteDeviceClaim.pair` does, for up
to 90 seconds, and can tell the app so it shows "Approve on your Mac"). Once
the user has allowed it, the Mac answers `{"proof": "<base64url>"}`, where `proof` is
`HMAC-SHA256(key: S, "cadence-claim/1/server\0" + nonce + "\0" + F_mac)` and
`F_mac` is the fingerprint of the certificate this server is using. The TV
computes the same with the `F` it saw and compares in constant time. Only
the Mac the phone vouched for knows `S`, and a server relaying to the real
Mac shows a different certificate, so an impostor and a relay both fail
here, before the TV sends anything it could use. The TV stops, and reports
`RemoteError.untrustedServer`. The request spends nothing.

**3. The TV redeems.** It pins `F` and sends

```
POST /pair/claim/redeem

{"claim": "<id>", "nonce": "<same>", "confirmation": "<base64url>"}
```

where `confirmation` is `HMAC-SHA256(S, "cadence-claim/1/device\0" + nonce + "\0" + F)`.
The labels differ, so neither HMAC can be replayed as the other. The Mac
checks it against its own fingerprint, spends the claim, pairs a device
with the claimed name (cleaned as any name is) and answers exactly as
`POST /pair` does, key included. Every refusal is the same 403
`{"error": "pairing_failed"}` for both POSTs: unknown, expired, used and wrong
alike. Both are exactly-JSON, 1 KB, and `POST` only, as `/pair` is, and each
refusal counts for the address's throttle.

| Rule | Value |
|---|---|
| The user allows it on the Mac | Required; No and no answer (60 s) drop the claim |
| Claims are held in memory | A restart of sharing forgets them |
| A claim works once | The check and the spending happen with nothing awaited between them |
| A claim expires | After 5 minutes |
| Wrong confirmations | 5, then the claim is cancelled |
| Claims waiting at once | 8 |
| `S` leaves the TV | Only in the QR code, seen by the phone, and from the phone to the Mac over its pinned connection |

**What this does not do.** A stolen key can still ask: it can make the Mac
show the question, and a user who says yes to a device they do not know has
let it in. That is why the question names both devices and defaults to No.
The Mac's Preferences lists every device by name and last seen, and the user
prunes it. A typed code still pairs nothing.

**Older Macs.** They route neither the endpoint nor the paths, and do not
advertise `cadenceDeviceClaims`. `getCadenceDeviceClaim` answers "Unknown
endpoint.", which `RemoteLibraryClient.authorize(_:)` turns into
`.newerServerNeeded`; the two paths answer 404, which
`RemoteDeviceClaim.pair` turns into the same. A claim has no id prefix in
`WireID`: it names no library object and never appears in a library answer.

**The client.** `RemoteLibraryClient.authorize(_:)` is the phone's half and
`RemoteDeviceClaim.pair(_:host:port:serverName:)` the TV's. The proof
arithmetic is shared in `DeviceClaimProof` so the two sides cannot disagree
on what is signed. `DeviceClaims` is the server's half, handed to
`LibraryServer` with the identity's fingerprint and the question to ask; a server given none behaves
as an older Mac.

## Being found on the network

When sharing is on, the server announces itself over Bonjour so a phone can
find it without being told an address.

**Service type `_cadence._tcp`** (decided 2026-11-13). The iOS app must list
it under `NSBonjourServices` and browse for it.

**The announcement is a name, a type and a port.** There is no TXT record. It
says a Cadence server is here, and nothing about what is in the library, which
devices are paired, or which version is running. A test reads the record back
and checks it is empty. The name is the Mac's name from System Settings.

**Being found is not being trusted.** Anyone on the network can see the
announcement and connect. They get a TLS handshake and then nothing without a
key. An announcement can also be faked by anything on the network, which is
why the phone trusts the fingerprint from the QR code and not the name it
discovered.

**Off unless asked for.** `HTTPListener.tls` advertises only when given a
name. A test starts one without and checks nothing new appears.

**What the app bundle needed** (`Scripts/make-app.sh`):

| Addition | Why |
|---|---|
| `com.apple.security.network.server` entitlement | A sandboxed build cannot listen without it |
| `NSBonjourServices` with `_cadence._tcp` | The announcement is not allowed unless the type is declared |
| `NSLocalNetworkUsageDescription` | The sentence macOS shows when it asks about local network use |

These are the only network additions. Nothing listens and nothing is
announced until the listener turns sharing on.

## Sharing in the app

Preferences has a Sharing section, built from the same rows and cards as the
rest of the page (decided 2026-11-13: follow the existing patterns, no
separate design pass). `SharingController` holds the state; `SharingBackend`
is the server behind it.

**Off until asked.** The setting defaults to off. Building the controller
starts nothing whatever the saved setting says: the app calls
`resumeIfEnabled()` once, at the end of a normal launch. The headless modes
(`--scan`, `--snapshot`, `--bench` and the rest) return before that line, so
none of them opens a port. The keychain is first read when sharing is
switched on; an app that never shares never asks for it.

**A failed start switches sharing off** and says so. The switch never reads
"on" while nothing is listening.

**Sharing is always visible.** While the server runs, the title bar shows
"Sharing" with a dot; it shows nothing otherwise. Clicking it opens
Preferences.

**Port 4533**, the one Subsonic servers use. If another program holds it the
system picks a free one; the Bonjour announcement and the pairing code carry
whichever it is.

**The pairing code** is the `cadence://pair` link as a QR code, black on
white. The Mac checks the link with the same reader the phone uses before it
shows it. The host in it is the Mac's `.local` name when it has one, else its
IPv4 address on the local network. The link holds the pairing token, so it is
drawn and nothing else: it is not logged, not put on the pasteboard and not
in the accessibility tree, where the code is named "Pairing code" and no
more. The code leaves the screen when the server says it no longer works
(used, run out, or spoiled by wrong guesses), and Preferences says which
device paired, or that none did.

**Paired devices** are listed with when they paired and when they last
connected. They stay listed with sharing off, so access can be taken away
without switching the server on. Removing one asks first, then locks the
device out at once. If the change cannot be written to disk, Preferences says
so: a device removed only in memory would be back after a restart.

**Can Edit**, a switch on each device's row, lets that device change
playlists, likes, memories and catalogs. It is off for every device until
turned on, including devices paired before it existed (their records have no
`canEdit` and read as off). Turning it off stops the device's next edit. A device learns
whether it may edit from `ping`, which answers `cadenceCanEdit` for the key
that asked, so it shows edit controls only when they will work.
An edit a device makes shows in the window as an agent's does: the changed
part is read again, and the banner names the device ("Vera's iPhone created
the playlist “Late night”"). A batch of several edits is one notice.

**The fingerprint** is shown in sixteen groups of four while sharing is on,
for comparing by eye with what the phone shows for a paired server.

**Preview mode** (snapshots, design review) uses a canned backend: no port,
no file, no keychain, a made-up Mac name and two made-up devices.

**Not checked yet:** the sandboxed app bundle creating the keychain key, and
macOS's local-network permission prompt. Both need the built app run by hand.

## The library on the wire

**Ids.** Every id a client sees is opaque and prefixed by kind, so an id sent
to the wrong endpoint fails to parse instead of finding something else.

| Kind | Form | Source |
|---|---|---|
| Song | `tr-` and a lowercase UUID | The track's stored id |
| Album | `al-` and 32 hex characters | `StableID`, a digest of artist, title and year |
| Artist | `ar-` and 32 hex characters | `StableID`, a digest of the album-artist name |
| Playlist | `pl-` and a lowercase UUID | The playlist's stored id |
| Playlist folder | `pf-` and a lowercase UUID | The folder's stored id |
| Catalog | `ca-` and a lowercase UUID | The catalog's stored id |
| Memory | `me-` and a lowercase UUID | The memory's stored id |
| Cover art | 64 hex characters | The artwork's content address |

An id that is malformed, of the wrong kind, never issued or no longer in the
library gets one answer: error 70, "Not found."

**Artists are album artists.** `getArtists` lists the names albums are filed
under, the same list the Mac app's Artists screen shows. A song's `artistId`
is therefore its album artist's id, which is the artist a client can open,
while its `artist` is the track artist as tagged.

**No paths.** The protocol's optional `path` field is never sent. A song
reports its extension and content type and nothing else about its file. The
library is presented as one music folder named "Library".

**`getAlbumList2` types.**

| Type | Behaviour |
|---|---|
| `alphabeticalByName`, `alphabeticalByArtist`, `newest`, `random` | Supported |
| `byYear` | Needs `fromYear` and `toYear`; a reversed range lists newest first |
| `byGenre` | Needs `genre`; matches ignoring case and accents, grouped as `getGenres` groups |
| `recent`, `frequent`, `highest`, `starred` | Answered with an empty list |

The last row is deliberate. The protocol defines those lists over play counts
and ratings kept per album id, which this library does not keep in that form.
An empty list is a valid answer and does not hand a client an error.

`size` defaults to 10 and is capped at 500. A value over the cap is brought
down to it; a value that is not a plain non-negative integer is error 10.

**`search3`.** Songs come from the store's full-text index, the same search
the Mac app uses, which builds its pattern from the letters and digits of the
query alone. Albums and artists match when every word of the query appears in
the name, ignoring case and accents. An empty query returns the whole library
a page at a time, as the protocol defines, which is how a client can mirror
the library's metadata. A non-empty query returns at most 100 songs in total.

**Playlists.** `getPlaylists` lists every playlist in the Mac's sidebar
order. Sidebar folders have no counterpart in the protocol, so the list
stays flat for other clients, and Cadence adds its own fields beside it:
`cadenceFolder`, the folders in the Mac's order (`id` is `pf-` and a lowercase
UUID, plus `name`; a folder may be empty), and on each playlist
`cadenceFolderId`, left out at the top level. A playlist whose folder is gone
is listed at the top level, as the Mac's sidebar shows it. A Mac from before
this sends neither, and a client then shows every playlist at the top level.
`getPlaylist` returns the songs in playlist order, with a song repeated
where the playlist repeats it. The Mac records when a playlist last changed
and not when it was made, so `created` and `changed` both carry that date, and
both are left out for a playlist older than the record. A playlist with no
cover of its own borrows the first one among its songs. Each playlist also
carries `cadenceVersion`, the version an edit to it is made against (see
"Edits from paired devices").

**Liked Songs are `getStarred2`.** Songs come back most recently liked first,
each with the moment it was liked in `starred`. The Mac likes songs only, so
the starred artist and album lists are always empty. A song carries `starred`
only in this answer; `getSong`, `getAlbum` and the rest do not report it.

**Songs carry OpenSubsonic's `replayGain`:** `trackGain` and `albumGain` in
decibels, `trackPeak` and `albumPeak` as linear amplitude, each left out when
the file has no tag for it, and the whole object left out for an untagged
file. Without it a client plays every file at its mastered level, and loud
masters play far above quiet ones. A Mac too old to send it reads as
untagged. The client adds a server's `baseGain`, which Cadence never sends.

Neither is changed through the Subsonic write endpoints, which are not
routed. A device allowed to edit changes both through `applyCadenceEdits`.

**Genres are `getGenres`,** grouped the way the Mac's Genres screen groups
them: an album sits under the tag most of its tracks carry, with case and
accents folded, and the name is the spelling the library uses most. So one
stray track does not put a record under a second genre, and `byGenre` lists
the same albums the genre's `albumCount` counts. Each genre also carries
`cadenceCoverArt`, up to four covers for a tile, which other clients ignore.

**Catalogs are Cadence's own `getCadenceCatalogs` and `getCadenceCatalog`,**
advertised as `cadenceCatalogs`. The protocol has nothing like them. The Mac
works the rules out, so a client never has to: the list gives each catalog's
name, its rules as the one line the Mac shows (`summary`), its album count
and up to four covers; `getCadenceCatalog` adds the albums, in the catalog's
own order, as list entries without songs. `getCadenceCatalog` also sends the
rules themselves as `cadenceRules`, for an editor: `match`, `sort` and
`rules`, each rule with `field`, `op` and `text`, `number` or `upperNumber`
as it needs, a playlist rule naming its playlist by `pl-…` id. It is the
shape `saveCatalog` takes back. Both carry `cadenceVersion`. A Mac from
before 0.4.12 sends neither, and a client leaves that catalog read-only.

A Mac from before 0.4.1 answers `getGenres` and both catalog endpoints with
"Unknown endpoint.", which the client turns into `newerServerNeeded`, so the
app can say to update Cadence on the Mac.

**Memories are `getCadenceMemories`,** advertised as `cadenceMemories`: every
memory, newest first. Each has its `me-…` id, the album it is about
(`albumId`, `album`, `albumArtist`, `year`), `songTitle` and `songArtist` when
it is about one song on that album, its `text`, `created`, `changed` and
`cadenceVersion`. A song is named by title and artist, not by id, because a
memory outlives the file it was written beside; `albumId` may name an album
that has left the library, and `getAlbum` then answers "Not found." Memories
move `libraryRevision` (migration v21), so a device sees a new one when it
next reloads.

**Lyrics are OpenSubsonic's `getLyricsBySongId?id=tr-…`,** advertised as
`songLyrics`, so other clients get them too. This is the one standard
extension among Cadence's own, and it is why the endpoint has no `Cadence`
in its name. Lyrics are a sidecar the user keeps beside the audio: `<track>.lrc`
(time-synced) or `<track>.txt` (plain), named as the audio file is with the
extension swapped. Nothing in Cadence fetches them; the personal skill
`lyrics-sidecar` writes them, and the apps only read what is there. The scanner
looks on every scan, not only a forced one, and keeps the text in `trackLyrics`
(migration v23), keyed by the audio file's URL with a size-and-mtime
fingerprint of the sidecar, as `folderArtistImage` is. `.lrc` wins over `.txt`
when both exist. Files over 64 KB, or not UTF-8, are skipped.
The server parses the file (`Lyrics`: `[mm:ss.xx]` stamps, several stamps per
line, `[offset:]`, enhanced-LRC word stamps dropped, untimed lines in a synced
file dropped) and answers `lyricsList.structuredLyrics`, one entry with
`synced`, `lang` `xxx` (a sidecar does not say), `displayArtist`,
`displayTitle` and `line`s of `start` (milliseconds, absent when unsynced) and
`value` (empty for a gap). A song with no lyrics, or an id naming no song,
answers an empty `structuredLyrics`, as the extension specifies; the client
reads that as none. An older Mac answers "Unknown endpoint.", which the client
turns into `.newerServerNeeded`, and the store into none. Lyrics move
`libraryRevision`. Not cached on the client: a song's words are read as it
plays, so a paired device offline shows none.

**Album histories are `getCadenceAlbumHistory?id=al-…`,** advertised as
`cadenceAlbumHistory`. A history is a `history.md` the user keeps in an
album's folder, or in the folder above when the audio sits in disc folders
(`CD1`, `Disc 2`). The scanner reads it on every scan, not only a forced one,
and keeps the text in `albumHistory` (migration v24), keyed by the file's
path with a size-and-mtime fingerprint, as `folderArtistImage` is. A file
goes to the album holding more than half the tracks it covers, so one in a
folder of mixed records goes to nobody. Files over 256 KB, or not UTF-8, are
skipped. The answer is `albumId`, `text` (the file as written, front matter
and all: the client parses it) and `changed`. An album without a history
answers "Not found.", as an album not in the library does; the client reads
both as no history. `getAlbum` adds `cadenceHasHistory: true` when there is
one, and leaves the field out otherwise, as a Mac too old to know does. The
id is only looked up, never used as a path. Histories move
`libraryRevision`, so an edited file reaches a device on its next reload.

## Edits from paired devices

`POST /rest/applyCadenceEdits?apiKey=…`, advertised as `cadenceEdits`. The
body is JSON, `Content-Type: application/json` (anything else is 415, as for
pairing), at most 256 KB:

```json
{"edits": [
  {"id": "<lowercase UUID>", "kind": "addSongs", "playlist": "pl-…", "songs": ["tr-…"]},
  {"id": "<lowercase UUID>", "kind": "renamePlaylist", "playlist": "pl-…", "name": "Dusk", "base": 1765800000123}
]}
```

**Who.** A device whose Can Edit switch is on (`PairedDevice.canEdit`).
Anyone else gets error 50, "This Mac doesn't allow edits from this device.",
and nothing is read from the body. A missing or wrong key is refused as on
every other endpoint.

**What.** `LibraryEditor` applies the edits in order, one batch at a time (it
is an actor), so the check that an edit is current and the write it allows
are not split by another device's batch. The rules on names, memory text and
catalog rules are the agent write tools', shared with `LibraryWriteTools`.

| Kind | Takes | Version |
|---|---|---|
| `setLiked` | `songs`, `liked` | — |
| `createPlaylist` | `playlist` (a new `pl-` id), `name`, `folder`? | — |
| `renamePlaylist` | `playlist`, `name` | `base` |
| `deletePlaylist` | `playlist` | `base` |
| `movePlaylist` | `playlist`, `folder`? (absent: top level) | — |
| `addSongs` | `playlist`, `songs` | — |
| `removeSongs` | `playlist`, `positions` | `base` |
| `moveSongs` | `playlist`, `positions`, `to` | `base` |
| `createFolder` | `folder` (a new `pf-` id), `name` | — |
| `renameFolder` | `folder`, `name` | — |
| `deleteFolder` | `folder` | — |
| `saveCatalog` | `catalog`, `name`, `rules` | `base` to change; none to create |
| `deleteCatalog` | `catalog` | `base` |
| `saveMemory` | `memory`, `text`; and `album` or `song` to create | `base` to change; none to create |
| `deleteMemory` | `memory` | `base` |

**New things are named by the device.** A device makes the id of a playlist,
folder, catalog or memory it creates, so edits it queues after the create can
name it before the Mac has seen it. An id already in use is refused.

**Stale edits are refused, not merged.** An edit that depends on what the
device last saw (positions, a rename, a delete, new text for a memory or
rules for a catalog) carries that item's `cadenceVersion` as `base`: its
`updatedAt` in whole milliseconds, 0 for a playlist older than the record.
Milliseconds rather than the protocol's ISO dates, which keep whole seconds,
so two edits in one second still read as two versions. If the item has
changed since, the edit is answered `stale` with the version now, and the
device reloads and shows the newer state. Edits that are right whatever
happened meanwhile carry no version: liking, adding songs to the end,
creating, filing a playlist. Folders keep no date, so their edits carry none
and the last rename wins.

**Things that went away meanwhile.** A song that has left the library is
skipped by `setLiked` and `addSongs`, which still apply to the rest. A
playlist created in a folder that has since been deleted is made at the top
level. Anything else that is gone answers `notFound`.

**Each edit once.** The answer to each edit is kept under the device and the
edit's id (`appliedEdit`, migration v22, pruned after 30 days). An edit sent
again, because the device never heard the answer, gets the same answer and
changes nothing. Ids are per device.

**Answers.** `cadenceEdits.edit` holds one answer per edit, in order: `id`,
`status` (`applied`, `stale`, `notFound`, `invalid`), `version` (the item's
new version when applied; its current one when stale) and, for `invalid`, a
`message`. One refused edit doesn't stop the rest. A body that is not a batch
(not JSON, no `edits`, an edit without a lowercase UUID `id`, one id twice,
more than 100 edits) is refused whole with error 10. If the library cannot be
written, the answer is error 0, "The library could not be changed."; the
edits answered before it are kept, and a device sending the batch again gets
their answers back.

**Whether to offer edits.** `ping` answers `cadenceCanEdit`, true when the
device asking may edit. A client offers edit controls only when it is true; a
Mac too old to send it reads as false.

**Older Macs** answer "Unknown endpoint." and don't list `cadenceEdits`, so a
client knows not to send edits to them.

**Cost.** Album lists are built from one grouped query over the track table
and never load tracks. `getAlbum` and `getArtist` read only the rows they
need. Nothing is cached between requests.

`make bench` times the server end to end, without a socket: authentication,
the store reads and the JSON encoding. On the 30,000-track synthetic library
(2,500 albums, 250 artists), one release-build run on an Apple silicon Mac:

| Request | Time |
|---|---|
| `getArtists` | 37 ms |
| `getAlbumList2`, newest, 500 albums | 40 ms |
| `getAlbumList2`, by name, 500 albums | 43 ms |
| `getAlbum` | 1 ms |
| `search3` "slow" | 78 ms |
| `search3` "a" (broad) | 119 ms |
| `search3`, empty query, 500 of each | 114 ms |

These are single runs, not averages. They are low enough that a cache is not
worth its invalidation yet. Search is the slowest because it reads the artist
and album lists on every call as well as the full-text index; that is the
place to look first if it ever matters.

## Audio and cover art

`stream`, `download` and `getCoverArt` answer with bytes, not an envelope. A
failure is still a JSON envelope; a client tells the two apart by content
type.

**The request names a thing by id; the server decides where it is.** A song
id is looked up in the library, and the library's own record says which file
to open. Nothing a client sends is used as, or joined into, a path.

**No transcoding.** `stream` and `download` both send the original file. The
protocol's `maxBitRate` and `format` parameters are ignored.

**Byte ranges.** One range in bytes is honoured, in the three forms a player
seeks with: `a-b`, `a-` and `-n`. An end past the file is brought back to its
last byte. A range that starts outside the file is 416 with the file's size.
Anything else, including several ranges at once, is ignored and answered with
the whole file, as RFC 9110 permits.

**Files are sent in 64 KB pieces**, each read only after the one before it
has been handed to the network, so a slow client holds one piece in memory
and not the file.

**A file is opened with `O_NOFOLLOW` and must be a regular file.** The path
was true when the library was scanned, not necessarily now. A file since
swapped for a symbolic link or a directory is refused, so the server only
sends what the scanner read. The file is opened before the response head is
sent: if it has gone or shrunk in between, the client gets a 500 and not a
head followed by a short body.

**A cover id must be a content address**: exactly 64 lowercase hex
characters. The artwork store builds a file name from the id, so this check
is what keeps a cover request inside the artwork folder.

**Cover sizes are rounded up to 64, 128, 256, 512 or 1024 pixels.** The
artwork store keeps one thumbnail file per cover per size; without the
rounding, a client could fill the disk by asking for every size in turn.
Sized covers are PNG. With no `size`, the stored original is sent.

**Image types are read from the bytes.** Cover bytes come from tags in music
files. JPEG, PNG, GIF and WebP are served; anything else is "not found".

The limit on concurrent streams per device and the timeout for a client that
stops reading are described under Limits.

## Limits

Set in `HTTPRequestParser.Limits`, `HTTPListener.Limits` and
`LibraryServer.Configuration`.

| Limit | Value | Refused with |
|---|---|---|
| Request line and headers | 16 KB | 431 |
| Request target | 8 KB | 414 |
| Headers | 64 | 431 |
| Query parameters | 64 | 414 |
| Request body, `GET` and `HEAD` | 0 bytes | 413 |
| Request body, `POST` | 1 KB, length declared | 413, or 411 with no length |
| Request body, `POST /rest/applyCadenceEdits` | 256 KB | 413 |
| Edits in one `applyCadenceEdits` | 100 | Error 10 |
| Open connections | 32 | Closed unanswered |
| Time to send the request head | 10 s | 408 |
| Failed sign-ins from one address | 10 in 60 s, then blocked for 60 s | 429 with `Retry-After` |
| Files being sent to one device at once | 4 | 429 with `Retry-After` |
| Time a client may go without reading a file it is being sent | 30 s | Connection closed |

**Failed sign-ins are limited by address.** A failed sign-in is a request
with a missing or wrong key, or a pairing request that was refused. Ten from
one address inside a minute and that address is refused for a minute: every
request, before any key is looked at, a correct key included. Checking a key
during a block would defeat it, since "is this key right?" is the answer a
guesser wants. Requests that succeed are never counted, and neither is an
error after a valid key, such as an unknown id.

This does not make keys safer; 256 random bits need no help. It stops a
device hammering the server, makes a pairing token's few attempts harder to
spend from one place, and keeps a broken client from flooding the log.

**The address is the socket's.** The listener takes it from the connection.
Nothing a client sends can change it: `X-Forwarded-For` and its relatives are
ignored, and a test sends them to check. At most 1,024 addresses are
remembered, so a flood of addresses cannot grow the table without end.

**A device may be sent four files at once.** A stream holds a file open and a
connection busy for as long as the client reads. Without a cap, one device or
one stolen key could take every connection. Only a response that will send a
file takes a place: an error, or a range outside the file, takes none.
Browsing is not limited by streams in use. A place is given back when the
connection closes, however it closes; the listener calls the response's
`onFinish` exactly once, including when the client left before the answer was
ready.

**A client that stops reading is dropped after 30 seconds.** Each piece of a
file must be taken by the network within the stall timeout. A test asks for a
64 MB file, reads nothing, and checks that the server closes the connection
and frees the place.

Not limited yet: the total rate of requests from a paired device. A device
with a valid key can ask as fast as its connections allow.

## The client

`CadenceRemote` is the other end: a library product, built for macOS and iOS,
that the iOS app uses to pair and to read the library. Apple frameworks only,
and it depends on CadenceCore alone, so it never pulls the server into the
phone.

| Type | Does |
|---|---|
| `RemotePairing.pair` | Trades a scanned `PairingPayload` for `RemoteCredentials` |
| `RemoteLibraryClient` | One method per endpoint: browse, search, playlists, likes, catalogs, memories, `download`, `coverArt`, `applyEdits` |
| `RemoteError` | Every failure, in terms the app can act on |
| `RemoteLibraryStore` | Another Mac's library as a `LibraryStore` and `MemoryStore`, for the Mac app as a client |
| `RemoteEditQueue` | Edits made on the device, kept on disk until the Mac answers them |
| `RemoteArtworkStore` | That library's covers as an `ArtworkStore`, kept on disk |

**The pin is checked on every request, by that request.** Each request passes
its own task delegate, which compares the SHA-256 of the leaf certificate
with the paired fingerprint and cancels the challenge on any other. A refused
challenge reaches the caller as a cancellation; because the check belongs to
the request, the client can tell it apart and report `.untrustedServer`. Host
name, expiry and chain are not consulted, as the certificate section explains.

**Pairing checks before it spends the token.** It connects to the address in
the code and checks the certificate first, so an impostor never sees the
token. It then reads the protocol version from `getOpenSubsonicExtensions`,
the one endpoint without a key, so a mismatched server is refused before it
makes a key no one could use. Only then does it `POST /pair`.

**The protocol version is checked on every answer**, not only at `connect()`,
so a Mac updated while the phone app is open is caught on the next request.
`RemoteLibraryClient.protocolVersion` must equal the server's
`cadenceProtocolVersion`; a test fails if they part.

**Nothing keeps a URL with a key in it.** The protocol puts the key in the
query string, so the session is ephemeral with no URL cache and no cookies.
`RemoteCredentials` holds the key, and the app must keep it in the keychain.

**Errors.** Codes 40 to 44 all become `.notPaired`: whichever it is, the way
in is gone and pairing again is the fix. 70 is `.notFound`, 429 is
`.busy(retryAfter:)`. "Not connected" is `.offline`; every other transport
failure, from a timeout to a refused connection, is `.unreachable`, which is
what a sleeping Mac looks like. A cancelled task throws `CancellationError`,
as `TrackSource` requires.

**Mapping.** `Track(remote:)`, `Album(remote:)`, `Artist(remote:)` and
`Playlist(remote:)` turn answers into CadenceCore's models. Track and playlist
ids are the Mac's own UUIDs, read back out of `tr-` and `pl-` ids, and an
album's key is rebuilt from the same artist, title and year, so its
`stableID` is the id the server sent. A remote track's `url` is
`cadence-remote://song/<id>?suffix=flac`: it names the song and nothing about
the server, so a saved queue survives the Mac's address changing. A song
fetched without its album names only its own artist, which then stands in for
the album artist until the album is loaded.

**Playing.** `RemoteTrackSource` is the `TrackSource` for a paired library. It
downloads a song's whole file into a cache folder and hands the engine that
file. Two callers asking for one song share one download; a caller that is
cancelled (a skip) is answered at once, and the download stops when no one is
left waiting. A download is written to a hidden partial file and renamed into
place only when complete. The folder has a byte budget, 2 GB by default; past
it, the files used longest ago are removed, never the ones handed out most
recently, which an engine may have open. Failures reach the engine as
`PlaybackError.engine` with `RemoteError.message`, a sentence for the listener.

On the Mac, `SFBPlayerEngine` takes a `TrackSource` too. A file URL plays
as it always has, without asking the source, so the Mac's own library is
untouched. Any other location is fetched in a task: `play` returns at once,
the controller shows the track as loading, and a failed download arrives as
`.failed`. Every `play` and `stop` starts a new generation, so a download that
lands after the listener has moved on is dropped. The next track is fetched
as soon as the controller asks for it and queued for SFB's gapless handoff.
Events name the location the controller asked for, never the cached file.
`Cadence --play <folder> --remote` runs the same files through this path
with a stand-in source.

**Browsing without the Mac.** `RemoteMetadataCache` keeps the last answer to
each browse request as a file, keyed by a digest of the endpoint and its
parameters, as the recon note chose: no database, so GRDB stays off the
phone. Browse methods take `source: .cache` to read it without asking the
Mac, and throw `.notCached` when there is nothing. Search, single songs and
random album lists are never cached. An answer is stored only after it has
decoded, and the key is never part of a file name or a file.

**Reconnecting.** `RemoteConnection` holds one state for the app to show:
connecting, connected, offline, unreachable, or needs attention. It watches
the network with `NWPathMonitor`. A Mac that does not answer is retried after
2, 4, 8… seconds, at most a minute apart, and at once when the network
changes. A busy Mac is retried when it said to. A revoked key, a changed
certificate or a version mismatch is `.needsAttention` and is not retried
until the app calls `retryNow()`, since only the user can fix it. A request
that fails with `.unreachable` while connected is reported with
`connectionLost(_:)`, which starts reconnecting.

**The Mac as a client.** The Mac app loads its whole library at once and
works out albums, artists and genres from `allTracks()`. So rather than teach
its screens to page through a server, `RemoteLibraryStore` lists every song
once, 500 at a time through an empty `search3`, and answers the other reads
from that listing. Songs carry OpenSubsonic's `displayAlbumArtist`, so a
compilation track listed on its own still groups under its album; a server
too old to send it falls back to the song's artist. Playlists are fetched one
at a time, since the list answer has no songs. Each read goes to the network
first and to the metadata cache when the Mac is offline, unreachable or busy;
with nothing cached, the network's error is thrown. Only the empty `search3`
is cached, as it is the library listing. Playlist folders come from
`getPlaylists`. Catalogs come from `getCadenceCatalogs` and then
`getCadenceCatalog` for each, with the albums the Mac picked out: the rules
are not sent, and they test data the listing doesn't carry (labels, the Mac's
own playlist ids), so the client never works them out itself; the rules come
too, for editing. A Mac too old to share catalogs shows none. Memories come
from `getCadenceMemories`, and an album's history from
`getCadenceAlbumHistory`, none from a Mac too old to share them. Custom artist images and the library's size are
not part of the protocol and read as empty. Writes are edits, below; with no
queue, or before the Mac has said it takes them, every write throws
`RemoteError.readOnly` without asking the Mac.
`RemoteArtworkStore` fetches covers by the id a track already holds and keeps
each answer on disk under a digest of the id and size.

**Edits from the client.** `RemoteLibraryStore`'s writes turn into
`RemoteEdit`s and go into a `RemoteEditQueue`, and return at once. The queue
is a JSON file, written whole and atomically on every change, so edits made
while the Mac is asleep or out of reach survive a relaunch.
`sendPendingEdits()` sends them in batches of up to 100 whenever something
is queued, the Mac answers again, or `ping` says edits are taken. An edit
leaves the queue only on an answer: applied, or refused as `stale`,
`notFound` or `invalid`. A network failure keeps it, and since the Mac keeps
each answer under the edit's id, an edit whose answer was lost is sent again
and changes nothing twice. A batch refused whole (error 10) is dropped, so it
can't block the edits behind it forever. Error 50 is `.editsNotAllowed`: the
edits wait, and the store stops taking new ones until `ping` says otherwise.

*Versions.* An edit made against a version (a rename, a delete, songs removed
or moved, new rules or text) carries the version the store last read as
`base`. New things are given an id on the device; their version is
`unknownVersion` until the Mac answers. When the Mac applies an edit and
answers with the item's new version, the queue moves the edits after it on
the same item, made against the same version, on to the new one. So several
edits to one playlist can wait together without the second being refused as
stale because of the first. A batch stops before an edit that checks a
version on an item an earlier edit in that batch changes, so it is sent once
the answer says what the version has become.

*What shows meanwhile.* Reads lay the waiting edits over what the Mac sent
(`RemoteEditOverlay`), so a change shows at once and still shows while the
Mac is away. Renames, deletes, likes, filing and creating come out the same
however often they are laid on, so they always are. Adding, removing and
moving songs are laid on only while the playlist is still at the version the
edit was made against: once the Mac has applied one, the version has moved,
and laying it on again would add the songs twice. The waiting edits are read
before the Mac is asked, so an edit sent while an answer is on its way is in
one or both, never neither. A new catalog shows its name and rules at once
and its albums once the Mac has worked them out.

*Refusals* leave the queue: the app reads the library again, which shows the
Mac's version, and says that a change couldn't be made and why. No merging.

Not editable from a client: playlist and artist images, the songs
themselves, and the Mac's sidebar order. A playlist can be filed in another
folder there, not moved within one.

**Editing a library on the phone.** A library on the phone
itself (`LocalLibrary`, in CadenceLocal) is read through the same client
and an in-process server, but its playlists and likes are edited around
the protocol, straight in its own store, by `LocalLibrary`'s editing
methods. They take the wire ids the screens hold (`tr-…`, `pl-…`), which is
why `WireID` is `package` rather than internal, and refuse any other id.
Each write moves `libraryRevision` through the store's triggers, as an
edit on the Mac does; the app clears its metadata cache and reloads.

Catalogs and memories are edited the same way. A catalog is named by its
`ca-…` id; since the protocol sends a catalog's summary and not its rules,
the phone's editor reads the rules with `LocalLibrary.catalog(_:)` and its
suggestions and live count with `catalogEditor()`, both straight from the
store. Memories are read and written through `LocalLibrary`: an album by
its stable id, a song by its `tr-…` id, and a memory by its own UUID. A
memory write moves the revision, as it does on the Mac (migration v21).

## The Mac as a client

The Mac app can show another Mac's library instead of its own: a work laptop
playing the music kept on a personal one. One library at a time, chosen in
Preferences › Library.

**Pairing.** A Mac has no camera, so the Sharing pane's code has a Copy Link
button beside it. The link is the same `cadence://pair` URL the QR code holds.
On the other Mac it is either opened, since the app registers the scheme, or
pasted into Preferences. Either way Preferences asks before pairing. Pairing
is `RemotePairing.pair`, as on the phone, and the credentials go in the
keychain under `com.formgeist.cadence.pairing`, this device only. One paired
Mac at a time; pairing with another replaces it and removes what was kept
for the first.

**Switching relaunches.** The store, the engine's track source, Now Playing,
the folder watcher and the sharing server are all built once at launch, for
one library. So choosing a library writes the choice to `Cadence.librarySource`
and reopens the app. A copy run outside its bundle, as `swift run` runs it,
cannot reopen itself and says so.

**What the paired library is built from.** `AppContainer` puts
`RemoteLibraryStore` under `AppModel`, `RemoteArtworkStore` under the artwork
loader and Now Playing, and `RemoteTrackSource` under `SFBPlayerEngine`.
Listening history and Deezer's similar-artist answers are kept on this Mac, in
`Application Support/Cadence/Remote/<fingerprint>/history.sqlite`, since the
paired library cannot hold them. Edits waiting for the Mac are beside them in
`edits.json`: Application Support rather than Caches, since they are the
user's work. Metadata, covers and downloaded tracks are in
`Caches/Cadence/Remote/<fingerprint>/`. Forgetting the Mac removes both.

**Settings kept apart.** `PerLibrarySettingsStore` files the queue, recents,
the selected tab, collapsed folders and the sharing switch under their own
keys for the paired library, so switching back finds this Mac's queue where
it was. Volume, scrobbling and sort orders are shared.

**Editing, when the other Mac allows it.** `AppModel.canEditLibrary` is
true for a paired library once its `ping` says `cadenceCanEdit`
(`pairedMacTakesEdits`), and then playlists and folders, likes, memories and
catalogs can be changed here, through the edit queue above. The answer is
kept between launches, so a Mac that is away at launch can still be edited
here and the edits wait for it. Until then it is
false, and hides what would change them; liked tracks keep their heart, and
the Memories tab is hidden. `AppModel.ownsLibrary` is false for any paired
library, and hides what only the other Mac can change: Remove from Library,
artist and playlist images, imports and folders, the library's size and the
sidebar order. The store refuses those writes as well, and a refusal reaches
the banner as `RemoteError.readOnly`'s sentence. The Sharing and Agents
sections are hidden: this Mac shares only its own library.

Preferences › Library says whether the other Mac takes this one's edits and,
while any wait, how many, with Discard. A change the Mac refused reaches the
banner ("A change couldn't be made on Studio Mac: what was changed had
changed there first."), and the library is read again. A new catalog's
albums are read as soon as the Mac has taken it. The catalog editor's live
count is left out for a Label rule: the listing has no labels, so only the
other Mac can say which albums one picks out.

**Connection.** `RemoteConnection` runs for the session, and the title bar
shows Remote, Offline, Away or Check beside the gear, with the full sentence
in the tooltip and in Preferences. A failed download has the connection
check, since it is often the first sign the other Mac has gone to sleep.
When the Mac answers again, the library loads again.

**Changes on the other Mac.** `ping` answers with `cadenceLibraryRevision`, a
number kept in the library database (`libraryRevision`, migration v16).
Triggers on `track`, `playlist`, `playlistItem` and `likedTrack` (and, from
migration v18, `playlistFolder`; from v19, `catalog`; from v21, `memory`) move it on
every insert, update and delete, so the scanner, the app and agents all move
it without each remembering to. Plays do not. While connected, the client
pings every 30 seconds and whenever the app comes to the front;
`LibraryRevisionWatcher` compares the number with the last one, and a
different one reloads the library. A Mac too old to send it is never
reported as changed.

## Testing

- **Parser**: accepted and refused inputs case by case, plus two seeded fuzz
  tests (random bytes, and mutations of a valid request) that assert it never
  crashes.
- **Endpoints**: called directly on `LibraryServer`, against a real SQLite
  store in a temporary folder, with a key generated for the test run. They
  include hostile ids and queries, and a check that no response contains a
  path.
- **Fuzzing in CI.** The fuzz tests are ordinary tests with fixed seeds, so
  they run on every push and a failure reproduces: the request parser (random
  bytes, mutated `GET`, mutated `POST`), mutated `applyCadenceEdits` bodies,
  byte ranges, and the pairing payload.
- **Edits**: `EditEndpointTests` sends every kind of edit to a real store,
  with stale versions, replayed ids, refused devices and malformed batches.
- **Large data.** Tests compare big blobs with a helper that returns a `Bool`.
  A failed `#expect(a == b)` on 300,000 bytes made the test framework spend
  over eight minutes computing a difference to print.
- **Sharing controller**: against a fake backend, so the switch, quick
  toggles, failed starts, pairing and removal are tested without a port. The
  real backend is tested against a scratch library, a scratch device file and
  a keychain item of its own.
- **Socket**: a loopback listener driven by `URLSession`, and by raw streams
  for the cases `URLSession` cannot produce (silence, garbage).

- **Edits from a client**: `RemoteEditTests` runs `RemoteLibraryStore` against
  a live server and a real store: every kind, refusal when the Mac turned
  edits off, a stale edit, several edits to one playlist queued together,
  edits made with the Mac away that survive a relaunch and go once it is
  back, an edit applied once although sent twice, and the queue's file read
  back edit for edit.
- **Client**: `CadenceRemoteTests` starts a real server on the loopback
  interface over TLS, pairs with it from a pairing code, browses, and
  downloads a song's bytes. It checks that a wrong fingerprint is refused
  before the token is spent, that a revoked device is told so, and that a
  stopped server is unreachable. The track source, the metadata cache and
  the mapping are tested against the same live server; shared and cancelled
  downloads and the budget against a stand-in downloader that can hold a
  download open; reconnecting against a scripted server and network.

No key is stored in the repository. Tests generate one per run.
