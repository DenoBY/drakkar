#!/bin/sh
# Assembles build/Drakkar.app from the SwiftPM build: binary, drakkar-remote, Sparkle.framework, Ghostty
# resources, icon, drakkar-host for servers, Info.plist, signature.
# Usage: Scripts/package_app.sh [debug|release]  (VERSION=0.1.0 to stamp; a stamped build needs the updates' key)
#        APP_PATH=build/Other.app APP_NAME="Drakkar Other" for a bundle beside the everyday one
#        SIGN_IDENTITY="Apple Development: …" to choose the certificate, SIGN_IDENTITY=- for ad hoc
#        SIGN_HARDENED=1 for a release's signature: hardened runtime with Scripts/Drakkar.entitlements, secure
#        timestamp (Scripts/release.sh, with a Developer ID)
#        DRAKKAR_UNIVERSAL=1 for binaries and GhosttyKit of both arm64 and x86_64 (Scripts/release.sh); this Mac's
#        CPU only by default
#        DRAKKAR_HOST_BINARIES=<folder> to take drakkar-host-aarch64 and -x86_64 of this build from there
#        rather than build them with Scripts/build_host.sh (Docker); =none for an app without them, which
#        cannot install its host on a server. Without Docker running, the app is built as with =none
#        DRAKKAR_HOST_ARCHS=aarch64 for the host of one CPU only, as the scenarios take it for their Docker server;
#        both by default
#        DRAKKAR_BUILD=<build> to stamp the build Scripts/build_name.sh printed before the binaries of
#        DRAKKAR_HOST_BINARIES were built, so a change to the checkout meanwhile cannot part them
#        DRAKKAR_SPARKLE_PUBLIC_KEY=<base64> (a test key) for the EdDSA public key updates are checked against,
#        instead of Scripts/sparkle-public-key; DRAKKAR_SPARKLE_FEED=<url> for another appcast than drakkar.run's
set -eu
cd "$(dirname "$0")/.."

CONFIG=${1:-release}
VERSION=${VERSION:-0.0.0}
# The one build of the app and the drakkar-host it carries, VERSION+<commit>[.dirty]: a Mac and the host of its
# servers match it exactly. Taken before anything builds.
BUILD=${DRAKKAR_BUILD:-$(VERSION=$VERSION sh Scripts/build_name.sh)}
# A folder name on the server, unquoted in a shell line and in a Swift string, as Scripts/build_name.sh allows.
case $BUILD in
    '' | *[!A-Za-z0-9._+-]* | .* | *..*)
        echo "DRAKKAR_BUILD may hold only letters, digits and . _ + -, and not start with a dot." >&2
        exit 64
        ;;
esac
HOST_BINARIES=${DRAKKAR_HOST_BINARIES:-}
HOST_ARCHS=${DRAKKAR_HOST_ARCHS:-aarch64 x86_64}
for arch in $HOST_ARCHS; do
    case $arch in
        aarch64 | x86_64) ;;
        *)
            echo "DRAKKAR_HOST_ARCHS holds aarch64, x86_64 or both, not $arch." >&2
            exit 64
            ;;
    esac
done
# A build from source on a Mac without Docker still works, only without servers: that is the one thing it needs Docker for.
if [ -z "$HOST_BINARIES" ] && ! docker info >/dev/null 2>&1; then
    echo "Docker is not running: building Drakkar without drakkar-host, so it cannot connect servers." >&2
    echo "For servers, start Docker and run the script again." >&2
    HOST_BINARIES=none
fi
# The check below finds the build in drakkar-host by its bytes, and Swift keeps a string of up to 15 bytes inside
# the code rather than as bytes of its own.
if [ "$HOST_BINARIES" != none ] && [ ${#BUILD} -lt 16 ]; then
    echo "The build $BUILD is too short to be found in drakkar-host: a VERSION of x.y.z makes a longer one." >&2
    exit 64
fi
# Sparkle installs an update only if it is signed with the private half of this key. A local build (0.0.0) never
# starts Sparkle; a stamped build without the key could never take an update, so it is not built.
SPARKLE_KEY_FILE=Scripts/sparkle-public-key
SPARKLE_PUBLIC_KEY=${DRAKKAR_SPARKLE_PUBLIC_KEY:-}
if [ -z "$SPARKLE_PUBLIC_KEY" ] && [ -f "$SPARKLE_KEY_FILE" ]; then
    SPARKLE_PUBLIC_KEY=$(tr -d ' \n' <"$SPARKLE_KEY_FILE")
fi
if [ -n "$SPARKLE_PUBLIC_KEY" ] && [ "$(printf %s "$SPARKLE_PUBLIC_KEY" | base64 -D 2>/dev/null | wc -c | tr -d ' ')" != 32 ]; then
    echo "The Sparkle public key is not 32 bytes in base64: generate_keys prints it." >&2
    exit 64
fi
if [ "$VERSION" != 0.0.0 ] && [ -z "$SPARKLE_PUBLIC_KEY" ]; then
    echo "VERSION=$VERSION needs the updates' public key: put generate_keys' output in $SPARKLE_KEY_FILE" >&2
    echo "or pass DRAKKAR_SPARKLE_PUBLIC_KEY. Without it this build could never install an update." >&2
    exit 64
fi
SPARKLE_FEED=${DRAKKAR_SPARKLE_FEED:-https://drakkar.run/appcast.xml}
SPARKLE_KEY_PLIST=
if [ -n "$SPARKLE_PUBLIC_KEY" ]; then
    SPARKLE_KEY_PLIST="<key>SUPublicEDKey</key><string>$SPARKLE_PUBLIC_KEY</string>"
fi
# Agent and test builds pass their own id: macOS asks for notifications once per id.
BUNDLE_ID=${BUNDLE_ID:-dev.drakkar}
# Another bundle id needs another path: replacing the bundle a running Drakkar came from with a
# different id and signature makes macOS forget what the user allowed it (Screen Recording).
APP=${APP_PATH:-build/Drakkar.app}
# The name macOS shows in its permission prompts and the Dock.
APP_NAME=${APP_NAME:-Drakkar}
# The bundle is assembled and signed beside $APP, on the same volume, and only then put in its place: a launch of $APP
# meanwhile (a notification, LaunchServices) would find a half-written bundle whose signature does not match, and macOS
# kills such a process (Code Signature Invalid). The .new suffix keeps LaunchServices from taking it for an app.
STAGE=$(dirname "$APP")/.$(basename "$APP").new
# The bundle $APP was, set aside for the new one: each build has its own, as one a Drakkar still runs from stays.
OLDS=$(dirname "$APP")/.$(basename "$APP").old
OLD=$OLDS.$$
trap 'rm -rf "$STAGE"' EXIT

# Whether a process runs from the bundle at $1. macOS finds a running app's code by the path of its executable: deleted,
# the open and save panel's service fails the app's signature check and exits, so the app's NSOpenPanel never shows.
runs_from() {
    lsof -t -- "$1/Contents/MacOS/Drakkar" >/dev/null 2>&1
}

# A universal app: GhosttyKit's universal artifact, and SwiftPM builds each binary for both CPUs in one file.
# Everyday builds keep this Mac's CPU and GhosttyKit's native artifact.
if [ -n "${DRAKKAR_UNIVERSAL:-}" ]; then
    XCFRAMEWORK_TARGET=universal Scripts/build_ghosttykit.sh
    set -- --arch arm64 --arch x86_64
else
    Scripts/build_ghosttykit.sh
    set --
fi
swift build -c "$CONFIG" "$@" --product Drakkar
swift build -c "$CONFIG" "$@" --product drakkar-remote
BIN=$(swift build -c "$CONFIG" "$@" --show-bin-path)

rm -rf "$STAGE"
for old in "$OLDS"*; do
    if [ -e "$old" ] && ! runs_from "$old"; then rm -rf "$old"; fi
done
mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources" "$STAGE/Contents/Frameworks"
cp "$BIN/Drakkar" "$STAGE/Contents/MacOS/Drakkar"
# SwiftPM puts Sparkle.framework beside the binary and gives it only the rpath @loader_path; in the bundle the
# framework is in Contents/Frameworks. Its XPC services are for sandboxed apps only, and Drakkar is not sandboxed.
ditto "$BIN/Sparkle.framework" "$STAGE/Contents/Frameworks/Sparkle.framework"
rm -rf "$STAGE/Contents/Frameworks/Sparkle.framework/XPCServices" \
    "$STAGE/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices"
install_name_tool -add_rpath @executable_path/../Frameworks "$STAGE/Contents/MacOS/Drakkar"
# The command a surface of a server's terminal runs to attach to its session through the app.
cp "$BIN/drakkar-remote" "$STAGE/Contents/MacOS/drakkar-remote"
# libghostty finds terminfo next to its resources folder.
cp -R Vendor/ghostty-resources/ghostty Vendor/ghostty-resources/terminfo "$STAGE/Contents/Resources/"
Scripts/bundle_names.sh plain "$STAGE/Contents/Resources/ghostty/themes"
# Fonts from Resources/Fonts (OFL texts included); third-party licences next to them,
# Licenses/GhosttyKit for what libghostty links in statically; Drakkar's own LICENSE beside Licenses.
if [ -d Resources/Fonts ]; then cp -R Resources/Fonts "$STAGE/Contents/Resources/"; fi
cp -R Licenses "$STAGE/Contents/Resources/Licenses"
cp LICENSE "$STAGE/Contents/Resources/LICENSE"

# Rendered from assets/logo.svg by Scripts/render_icon.sh and committed.
cp assets/Drakkar.icns "$STAGE/Contents/Resources/Drakkar.icns"

# drakkar-host for each CPU a server may have, xz-compressed: the app unpacks the one a server needs and sends
# it over ssh (HostBinaries), so the server downloads nothing. compression_tool writes the xz the app's NSData reads.
if [ "$HOST_BINARIES" != none ]; then
    if [ -z "$HOST_BINARIES" ]; then
        HOST_BINARIES=build/host-package
        for arch in $HOST_ARCHS; do
            DRAKKAR_HOST_BUILD=$BUILD DRAKKAR_HOST_OUT=$HOST_BINARIES Scripts/build_host.sh "$arch"
        done
    fi
    for arch in $HOST_ARCHS; do
        binary=$HOST_BINARIES/drakkar-host-$arch
        # A binary of another build would be installed on every connect and never taken up.
        # A substring match: a clean build also rejects the binary of its .dirty one.
        if ! LC_ALL=C grep -qaF "$BUILD" "$binary" \
            || { [ "${BUILD%.dirty}" = "$BUILD" ] && LC_ALL=C grep -qaF "$BUILD.dirty" "$binary"; }; then
            echo "$binary is not of the build $BUILD: Scripts/build_host.sh with DRAKKAR_HOST_BUILD=$BUILD makes it." >&2
            exit 1
        fi
        # compression_tool now and then stops with "write: Input/output error" and leaves a cut archive: it is
        # packed beside the bundle, read back against the binary, tried once more, and only a whole one goes in.
        mkdir -p build/host-pack
        packed=build/host-pack/drakkar-host-$arch.xz
        unpacked=build/host-pack/drakkar-host-$arch
        for attempt in 1 2; do
            rm -f "$packed" "$unpacked"
            if compression_tool -encode -a lzma -i "$binary" -o "$packed" \
                && compression_tool -decode -a lzma -i "$packed" -o "$unpacked" \
                && cmp -s "$binary" "$unpacked"; then
                break
            fi
            if [ "$attempt" = 2 ]; then
                echo "Packing $binary with compression_tool failed twice: the archive does not read back whole." >&2
                rm -f "$packed" "$unpacked"
                exit 1
            fi
            echo "Packing $binary failed; trying once more." >&2
        done
        rm -f "$unpacked"
        mv "$packed" "$STAGE/Contents/Resources/drakkar-host-$arch.xz"
    done
fi

# The Ghostty commit GhosttyKit was built from, which the app writes in its log at each launch.
GHOSTTYKIT_COMMIT=$(cut -d" " -f1 Vendor/GhosttyKit.commit)
cat > "$STAGE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>Drakkar</string>
  <key>CFBundleIconFile</key><string>Drakkar</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <!-- The build the app and its drakkar-host share (HostBuildName.app). -->
  <key>DrakkarBuild</key><string>$BUILD</string>
  <!-- GhosttyKit's Ghostty commit (AppLog.ghosttyKitKey). -->
  <key>DrakkarGhosttyKit</key><string>$GHOSTTYKIT_COMMIT</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSObservationTrackingEnabled</key><true/>
  <!-- Sparkle: the appcast, the key an update's signature must match, a daily check without Sparkle asking for
       permission first, and a background download installed on quit (Settings › General switches both). -->
  <key>SUFeedURL</key><string>$SPARKLE_FEED</string>
  $SPARKLE_KEY_PLIST
  <key>SUEnableAutomaticChecks</key><true/>
  <key>SUAutomaticallyUpdate</key><true/>
  <!-- A folder dropped on the Dock icon opens as a project. Rank None: Finder never offers
       Drakkar as the app that opens folders. -->
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>Folder</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>None</string>
      <key>LSItemContentTypes</key><array><string>public.folder</string></array>
    </dict>
  </array>
  <!-- Programs in the terminals (claude's voice mode, scripts) ask through Drakkar: without
       these strings macOS denies them without a prompt. -->
  <key>NSMicrophoneUsageDescription</key><string>A program running in Drakkar would like to use your microphone.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>A program running in Drakkar would like to use speech recognition.</string>
  <key>NSCameraUsageDescription</key><string>A program running in Drakkar would like to use the camera.</string>
  <key>NSAppleEventsUsageDescription</key><string>A program running in Drakkar would like to use AppleScript.</string>
  <key>NSLocalNetworkUsageDescription</key><string>A program running in Drakkar would like to access the local network.</string>
  <key>NSBluetoothAlwaysUsageDescription</key><string>A program running in Drakkar would like to use Bluetooth.</string>
  <key>NSLocationUsageDescription</key><string>A program running in Drakkar would like to access your location.</string>
  <key>NSContactsUsageDescription</key><string>A program running in Drakkar would like to access your Contacts.</string>
  <key>NSCalendarsUsageDescription</key><string>A program running in Drakkar would like to access your Calendar.</string>
  <key>NSRemindersUsageDescription</key><string>A program running in Drakkar would like to access your reminders.</string>
  <key>NSPhotoLibraryUsageDescription</key><string>A program running in Drakkar would like to access your Photo Library.</string>
</dict>
</plist>
PLIST

# A certificate gives every build the same identity, so macOS keeps what the user allowed the app
# (Screen Recording, Accessibility) across rebuilds; an ad hoc signature is a new app each time.
# The first Apple Development identity in the keychain by default, ad hoc without one.
if [ -z "${SIGN_IDENTITY:-}" ]; then
    SIGN_IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null |
        sed -n 's/^ *[0-9]*) \([0-9A-F]\{40\}\) "Apple Development: .*$/\1/p' | head -n 1)
    SIGN_IDENTITY=${SIGN_IDENTITY:--}
fi
# Notarization takes only code with the hardened runtime and a secure timestamp, each piece of it; the timestamp asks
# Apple's server, so everyday builds go without both.
if [ -n "${SIGN_HARDENED:-}" ]; then
    set -- --options runtime --timestamp
    ENTITLEMENTS=Scripts/Drakkar.entitlements
else
    set -- --timestamp=none
    ENTITLEMENTS=
fi
Scripts/bundle_names.sh check "$STAGE"
# Inside out, without --deep: Sparkle's helpers, then its framework, then a helper in Contents/MacOS, each on its own
# before the bundle, whose signature seals them. Only the app has entitlements.
SPARKLE=$STAGE/Contents/Frameworks/Sparkle.framework
codesign --force --sign "$SIGN_IDENTITY" "$@" "$SPARKLE/Versions/B/Autoupdate"
codesign --force --sign "$SIGN_IDENTITY" "$@" "$SPARKLE/Versions/B/Updater.app"
codesign --force --sign "$SIGN_IDENTITY" "$@" "$SPARKLE"
codesign --force --sign "$SIGN_IDENTITY" "$@" "$STAGE/Contents/MacOS/drakkar-remote"
if [ -n "$ENTITLEMENTS" ]; then set -- "$@" --entitlements "$ENTITLEMENTS"; fi
codesign --force --sign "$SIGN_IDENTITY" "$@" "$STAGE"
codesign --verify --strict "$STAGE"

# Into place by two renames on one volume, the old bundle set aside first, then deleted: rename(2) does not replace a
# folder that holds files, and mv onto one moves the new bundle into it. Between the renames $APP is missing for a
# moment, which a launch then reports as such; it never finds a bundle that fails its signature. A Drakkar running from
# the old bundle keeps it (runs_from) until a build after it quits.
if [ -e "$APP" ]; then mv "$APP" "$OLD"; fi
mv "$STAGE" "$APP"
if [ -e "$OLD" ] && runs_from "$OLD"; then
    echo "Kept $OLD: a Drakkar runs from it; a build after it quits deletes it."
else
    rm -rf "$OLD"
fi
echo "Built $APP ($BUILD, $CONFIG)"
