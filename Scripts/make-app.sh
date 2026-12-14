#!/bin/bash
#
# Assembles Cadence.app from the SwiftPM build product.
#
# There is no Xcode on this machine and therefore no .xcodeproj, but an .app is
# just a directory with a known shape — and building one by hand unblocks
# everything that needs a real bundle identity: Now Playing and media keys, the
# app sandbox, security-scoped bookmarks, and window restoration.
#
# It also produces the layout the LGPL components require — lame, mpg123,
# libsndfile and tta are embedded as dynamic frameworks rather than merged into
# the binary — and ships every component's licence text alongside them.
#
# Replace with a real Xcode target when one exists; nothing here is precious.

set -euo pipefail

CONFIG="${CONFIG:-debug}"
APP="${APP:-build/Cadence.app}"
BUNDLE_ID="${BUNDLE_ID:-com.formgeist.cadence}"
VERSION="${VERSION:-0.1.0}"
# The build number. Every build gets a new one: chronod keeps a widget
# extension's descriptors and rendered snapshots per version, and goes on
# showing the old widget after a rebuild that keeps the same number.
BUILD="${BUILD:-$(date +%Y%m%d.%H%M%S)}"
ICONSET="${ICONSET:-Icon/AppIcon.iconset}"
# Set SIGN_IDENTITY to a Developer ID for distribution, and TEAM_ID alongside it
# so the keychain access group can be team-prefixed.
#
# Ad-hoc identity is the hash of the exact binary, so every rebuild is a new app
# to the keychain: the Last.fm session key prompts again, and the pairing with
# another Mac and the server's TLS key can no longer be read. A stable
# certificate fixes that; signing-identity.sh picks one (a self-signed
# "Cadence Local Signing", then an Apple Development certificate), falling back
# to ad-hoc. SIGN_IDENTITY=- forces ad-hoc.
if [ -z "${SIGN_IDENTITY:-}" ]; then
    SIGN_IDENTITY=$("$(dirname "$0")/signing-identity.sh")
fi
TEAM_ID="${TEAM_ID:-}"

# The App Group the app shares with its widget. macOS accepts a group named
# after the signing team without a provisioning profile, so it needs a
# certificate with a team (Apple Development or Developer ID); a self-signed
# or ad-hoc build has none, and its widget shows its empty state. The team is
# read from a throwaway signature rather than asked for, so it is always the
# one the build is actually signed with.
SIGNING_TEAM=""
if [ "$SIGN_IDENTITY" != "-" ]; then
    mkdir -p build
    PROBE=build/.team-probe
    cp /usr/bin/true "$PROBE"
    if codesign --force --sign "$SIGN_IDENTITY" --timestamp=none "$PROBE" 2>/dev/null; then
        SIGNING_TEAM=$(codesign -dvv "$PROBE" 2>&1 | sed -n 's/^TeamIdentifier=//p')
        [ "$SIGNING_TEAM" = "not set" ] && SIGNING_TEAM=""
    fi
    rm -f "$PROBE"
fi
APP_GROUP=""
GROUP_KEY=""
GROUP_ENTITLEMENT=""
if [ -n "$SIGNING_TEAM" ]; then
    APP_GROUP="$SIGNING_TEAM.$BUNDLE_ID"
    GROUP_KEY="<key>CadenceAppGroup</key>              <string>$APP_GROUP</string>"
    GROUP_ENTITLEMENT="<key>com.apple.security.application-groups</key> <array><string>$APP_GROUP</string></array>"
else
    echo "No team in the signature: the widget will have no App Group and stay empty." >&2
fi

# Build first, every time. --show-bin-path alone only reports where the binary
# would be, so a stale one left there by an older checkout was bundled as if it
# were current. SwiftPM's build is incremental; an up-to-date tree costs seconds.
swift build -c "$CONFIG" --product Cadence
swift build -c "$CONFIG" --product CadenceWidget
BUILT=$(swift build -c "$CONFIG" --show-bin-path)
BINARY="$BUILT/Cadence"

echo "Assembling $APP from $CONFIG, signed by ${SIGN_IDENTITY/#-/ad-hoc}"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"

cp "$BINARY" "$APP/Contents/MacOS/Cadence"

# SwiftPM resource bundles (fonts, and GRDB's) sit beside the binary and are
# found relative to it.
for bundle in "$BUILT"/*.bundle; do
    [ -e "$bundle" ] && cp -R "$bundle" "$APP/Contents/Resources/"
done

# The decoder frameworks, from whichever xcframework slice targets macOS.
for framework in $(find .build/artifacts -type d -name "*.framework" -path "*macos*"); do
    cp -R "$framework" "$APP/Contents/Frameworks/"
done

# The binary looks for them on @rpath; point that at the bundle.
install_name_tool -add_rpath "@executable_path/../Frameworks" \
    "$APP/Contents/MacOS/Cadence" 2>/dev/null || true

# The licence texts. LGPL components have to ship theirs, and the BSD ones ask
# for their notice to be reproduced in the material shipped alongside a binary,
# which for an app is the bundle. Copied rather than fetched at build time: a
# build that needs the network to be compliant is one that silently stops being
# compliant offline. See Licences/README.md for what each one covers.
mkdir -p "$APP/Contents/Resources/Licences"
cp Licences/*.txt Licences/README.md "$APP/Contents/Resources/Licences/"

# The font licences live beside the fonts they cover, not in Licences/, so they
# stay next to what they license in the source tree. They join the rest here.
cp Sources/CadenceDesign/Resources/OFL-*.txt "$APP/Contents/Resources/Licences/"

# The icon. An asset catalog would need actool, which is Xcode's; .icns is the
# format that predates it and iconutil ships with Command Line Tools, so the
# .iconset in Icon/ stays the source and the .icns is a build product.
if [ -d "$ICONSET" ]; then
    iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
    ICON_KEY='<key>CFBundleIconFile</key>              <string>AppIcon</string>'
else
    echo "No iconset at $ICONSET — bundling without an icon." >&2
    ICON_KEY=''
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>                  <string>Cadence</string>
    <key>CFBundleDisplayName</key>           <string>Cadence</string>
    <key>CFBundleIdentifier</key>            <string>$BUNDLE_ID</string>
    <key>CFBundleExecutable</key>            <string>Cadence</string>
    $ICON_KEY
    <key>CFBundlePackageType</key>           <string>APPL</string>
    <key>CFBundleShortVersionString</key>    <string>$VERSION</string>
    <key>CFBundleVersion</key>               <string>$BUILD</string>
    <key>LSMinimumSystemVersion</key>        <string>14.0</string>
    <key>NSHighResolutionCapable</key>       <true/>
    <key>NSSupportsAutomaticTermination</key><true/>
    $GROUP_KEY
    <key>LSApplicationCategoryType</key>     <string>public.app-category.music</string>

    <!-- Library sharing. macOS asks before an app uses the local network,
         and shows this sentence when it does. The service type is the one
         the server announces itself under; it must be declared here for the
         announcement to be allowed. -->
    <key>NSLocalNetworkUsageDescription</key>
    <string>Cadence uses the local network to share your library with your paired devices when you turn sharing on, and to play another Mac's library when you pair with one.</string>
    <key>NSBonjourServices</key>
    <array><string>_cadence._tcp</string></array>

    <!-- cadence://pair links: the pairing link another Mac's Sharing pane
         copies, opened here from Messages, Mail or Safari. -->
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key>     <string>com.formgeist.cadence.pairing</string>
            <key>CFBundleURLSchemes</key>
            <array><string>cadence</string></array>
        </dict>
    </array>

    <!-- The drag type for tracks moving onto a playlist. Declared so the
         identifier UTType(exportedAs:) forms in PlaylistActions.swift is a
         real one rather than a type the system invents per launch. Spelled
         out rather than built from $BUNDLE_ID: the Swift side is a literal,
         and an overridden bundle id must not silently split the two. -->
    <key>UTExportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key>   <string>com.formgeist.cadence.track-ids</string>
            <key>UTTypeDescription</key>  <string>Cadence Tracks</string>
            <key>UTTypeConformsTo</key>
            <array><string>public.data</string></array>
            <key>UTTypeTagSpecification</key>
            <dict/>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key>   <string>com.formgeist.cadence.playlist-reorder</string>
            <key>UTTypeDescription</key>  <string>Cadence Playlist Row</string>
            <key>UTTypeConformsTo</key>
            <array><string>public.data</string></array>
            <key>UTTypeTagSpecification</key>
            <dict/>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key>   <string>com.formgeist.cadence.queue-reorder</string>
            <key>UTTypeDescription</key>  <string>Cadence Queue Row</string>
            <key>UTTypeConformsTo</key>
            <array><string>public.data</string></array>
            <key>UTTypeTagSpecification</key>
            <dict/>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key>   <string>com.formgeist.cadence.playlist-move</string>
            <key>UTTypeDescription</key>  <string>Cadence Sidebar Playlist</string>
            <key>UTTypeConformsTo</key>
            <array><string>public.data</string></array>
            <key>UTTypeTagSpecification</key>
            <dict/>
        </dict>
    </array>
</dict>
</plist>
PLIST
plutil -lint "$APP/Contents/Info.plist" > /dev/null

# The sandbox is what PLAN.md §5 requires, and answering its sample-rate
# question needs a genuinely sandboxed build. Set SANDBOX=0 to test the
# difference.
if [ "${SANDBOX:-1}" = "1" ]; then
    {
        cat <<'ENTITLEMENTS'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.app-sandbox</key>                        <true/>
    <key>com.apple.security.files.user-selected.read-only</key>       <true/>
    <!-- Without this the user's music folder is inaccessible on the second
         launch, and there is no workaround. PLAN.md §5. -->
    <key>com.apple.security.files.bookmarks.app-scope</key>           <true/>
    <!-- Scrobbling talks to Last.fm — issue #95. A sandboxed build makes no
         outbound connection without this. -->
    <key>com.apple.security.network.client</key>                      <true/>
    <!-- The library server accepts connections from paired devices on the
         local network. It listens only while the user has turned sharing
         on; without this a sandboxed build cannot listen at all. -->
    <key>com.apple.security.network.server</key>                      <true/>
ENTITLEMENTS

        # keychain-access-groups is checked against the signature's team
        # identifier. Ad-hoc signing (SIGN_IDENTITY=-) has none, and neither
        # does a self-signed local certificate; on current macOS an
        # unvalidatable access group is not a soft keychain failure — the whole
        # process is killed at spawn ("Launchd job spawn failed",
        # RBSRequestErrorDomain 5). So it goes in only when TEAM_ID names the
        # Developer ID team the group is prefixed with; every other build ships
        # without it and uses the app's own default access group, which is all
        # a single app needs. `swift run` is unaffected — it uses the login
        # keychain. See KeychainStore, and issue #8 for the signed build.
        if [ -n "$GROUP_ENTITLEMENT" ]; then printf '    %s\n' "$GROUP_ENTITLEMENT"; fi
        if [ -n "$TEAM_ID" ]; then
            printf '    <key>keychain-access-groups</key>\n'
            printf '    <array><string>%s.%s</string></array>\n' "$TEAM_ID" "$BUNDLE_ID"
        fi

        cat <<'ENTITLEMENTS'
</dict>
</plist>
ENTITLEMENTS
    } > build/cadence.entitlements
    ENTITLEMENT_ARGS=(--entitlements build/cadence.entitlements)
else
    ENTITLEMENT_ARGS=()
fi

# The widget extension. Xcode would make this a target; here it is a SwiftPM
# executable wrapped in the .appex shape by hand. Its bundle id must start with
# the app's, and it must be sandboxed whatever SANDBOX says: macOS refuses to
# load a widget extension that is not.
WIDGET="$APP/Contents/PlugIns/CadenceWidget.appex"
mkdir -p "$WIDGET/Contents/MacOS"
cp "$BUILT/CadenceWidget" "$WIDGET/Contents/MacOS/CadenceWidget"
# The faces the widget draws with. FontLoader finds the bundle in the
# extension's own Resources.
mkdir -p "$WIDGET/Contents/Resources"
cp -R "$BUILT/Cadence_CadenceDesign.bundle" "$WIDGET/Contents/Resources/"
cat > "$WIDGET/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>                  <string>CadenceWidget</string>
    <key>CFBundleDisplayName</key>           <string>Cadence</string>
    <key>CFBundleIdentifier</key>            <string>$BUNDLE_ID.widget</string>
    <key>CFBundleExecutable</key>            <string>CadenceWidget</string>
    <key>CFBundlePackageType</key>           <string>XPC!</string>
    <key>CFBundleInfoDictionaryVersion</key> <string>6.0</string>
    <key>CFBundleShortVersionString</key>    <string>$VERSION</string>
    <key>CFBundleVersion</key>               <string>$BUILD</string>
    <key>CFBundleSupportedPlatforms</key>    <array><string>MacOSX</string></array>
    <key>LSMinimumSystemVersion</key>        <string>14.0</string>
    $GROUP_KEY
    <key>NSExtension</key>
    <dict>
        <key>NSExtensionPointIdentifier</key> <string>com.apple.widgetkit-extension</string>
    </dict>
</dict>
</plist>
PLIST
plutil -lint "$WIDGET/Contents/Info.plist" > /dev/null

# The App Intents metadata the widget's buttons need. Xcode runs this step
# itself; without it, a click is refused ("Missing: <bundle>:<Intent>" from
# linkd) and nothing happens. SwiftPM's build already writes the compiler's
# constant values for the intents; Xcode's metadata processor turns them into
# Metadata.appintents inside the extension. Needs a full Xcode.
if PROCESSOR=$(xcrun -f appintentsmetadataprocessor 2>/dev/null); then
    # The newest is the one this build just wrote: CadenceWidget.swiftconstvalues
    # in Debug, CadenceWidget-primary.swiftconstvalues in Release (whole module).
    CONSTS=$(ls -t .build/out/Intermediates.noindex/*/*/CadenceWidget-p.build/Objects-normal/*/CadenceWidget*.swiftconstvalues 2>/dev/null | head -1 || true)
    if [ -n "$CONSTS" ]; then
        LISTS=$(mktemp -d)
        cp "$(dirname "$CONSTS")/CadenceWidget.SwiftFileList" "$LISTS/sources"
        echo "$PWD/$CONSTS" > "$LISTS/consts"
        : > "$LISTS/metadata"
        "$PROCESSOR" --force --quiet-warnings \
            --output "$WIDGET/Contents/Resources" \
            --toolchain-dir "$(dirname "$(dirname "$(dirname "$PROCESSOR")")")" \
            --module-name CadenceWidget \
            --sdk-root "$(xcrun --sdk macosx --show-sdk-path)" \
            --xcode-version "$(xcodebuild -version | sed -n 's/Build version //p')" \
            --platform-family macOS --deployment-target 14.0 \
            --target-triple "$(uname -m)-apple-macos14.0" \
            --source-file-list "$LISTS/sources" \
            --swift-const-vals-list "$LISTS/consts" \
            --metadata-file-list "$LISTS/metadata" \
            --binary-file "$WIDGET/Contents/MacOS/CadenceWidget" > /dev/null 2>&1 \
            || echo "App Intents metadata failed: the widget's buttons will do nothing." >&2
        rm -rf "$LISTS"
    else
        echo "No constant values for CadenceWidget: the widget's buttons will do nothing." >&2
    fi
else
    echo "No appintentsmetadataprocessor (needs Xcode): the widget's buttons will do nothing." >&2
fi
cat > build/widget.entitlements <<ENTITLEMENTS
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.app-sandbox</key> <true/>
    $GROUP_ENTITLEMENT
</dict>
</plist>
ENTITLEMENTS

# Frameworks first, then the app: nested code must be signed before its host.
for framework in "$APP/Contents/Frameworks"/*.framework; do
    codesign --force --sign "$SIGN_IDENTITY" --timestamp=none "$framework" 2>/dev/null
done
codesign --force --sign "$SIGN_IDENTITY" --timestamp=none \
    --entitlements build/widget.entitlements "$WIDGET"
# Guarded expansion: bash 3.2 is what macOS ships, and there an empty array
# expanded as "${a[@]}" under `set -u` is an unbound variable rather than
# nothing at all — which is why SANDBOX=0 could not build.
codesign --force --sign "$SIGN_IDENTITY" --timestamp=none \
    ${ENTITLEMENT_ARGS[@]+"${ENTITLEMENT_ARGS[@]}"} "$APP"

codesign --verify --deep --strict "$APP" && echo "signature OK"
echo "$APP ready"
