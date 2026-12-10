#!/bin/sh
# Builds a release of Drakkar: the app universal (arm64 and x86_64), stamped with the version, carrying drakkar-host
# for both CPUs and signed with the Developer ID under the hardened runtime; checked, put in a .dmg signed with the
# Developer ID, notarized by Apple and stapled, then signed with the updates' EdDSA key. Prints the build's entry for
# the site's releases.ts, the Homebrew cask's version and sha256, and the commands that upload the .dmg to R2 and then
# delete the previous one (R2 keeps only the latest build); it changes nothing in R2 or the tap itself.
#
# Usage: Scripts/release.sh [--no-host] [--no-notarize] [--ed-key-file <file>] <version>
#   <version>            x.y.z, the CFBundleVersion Sparkle compares
#   --ed-key-file <file> the private key in a file (base64, as generate_keys -x writes it) rather than the keychain's
#   --no-host            for a test of this script only: an app without drakkar-host, and the appcast of
#                        DRAKKAR_SPARKLE_FEED allowed; never a release
#   --no-notarize        for a test of this script only: everything but the upload to Apple, its ticket and the
#                        Gatekeeper checks that need it; never a release
#   DEVELOPER_ID         the certificate the app and the .dmg are signed with, by its name in the keychain
#                        ("Developer ID Application: Your Name (TEAMID)"); unset, the keychain's only Developer ID
#                        Application identity
#   NOTARY_PROFILE       notarytool's keychain profile (xcrun notarytool store-credentials), drakkar by default
#   APP_PATH             the bundle to build, build/release/Drakkar.app by default (not the everyday build/Drakkar.app);
#                        the .dmg goes beside it as Drakkar-<version>.dmg
#   Other variables pass on to Scripts/package_app.sh (BUNDLE_ID, DRAKKAR_SPARKLE_PUBLIC_KEY…).
set -eu

FEED=https://drakkar.run/appcast.xml
BUCKET=drakkar-builds
SIGN_UPDATE=.build/artifacts/sparkle/Sparkle/bin/sign_update

usage() {
    echo "Usage: Scripts/release.sh [--no-host] [--no-notarize] [--ed-key-file <file>] <version>" >&2
    exit 64
}

NO_HOST=
NO_NOTARIZE=
KEY_FILE=
VERSION=
while [ $# -gt 0 ]; do
    case $1 in
        --no-host) NO_HOST=1 ;;
        --no-notarize) NO_NOTARIZE=1 ;;
        --ed-key-file)
            [ $# -gt 1 ] || usage
            KEY_FILE=$2
            shift
            ;;
        -*) usage ;;
        *)
            [ -z "$VERSION" ] || usage
            VERSION=$1
            ;;
    esac
    shift
done
case $VERSION in
    *[!0-9.]* | *.*.*.* | 0.0.0) VERSION= ;;
esac
case $VERSION in
    [0-9]*.[0-9]*.[0-9]*) ;;
    *)
        echo "The version is x.y.z of digits, not 0.0.0 (a local build)." >&2
        exit 64
        ;;
esac
# No idle or display sleep for the half hour a release takes: a sleeping Mac stalls the build and lets notarization's
# wait time out, and a display that sleeps locks the screen, after which notarytool can't read its profile from
# Keychain. -w ends caffeinate with this script, however it exits.
caffeinate -di -w $$ &

# The key file as the caller named it; the rest from the checkout, as Scripts/package_app.sh takes APP_PATH.
if [ -n "$KEY_FILE" ]; then
    if [ ! -r "$KEY_FILE" ]; then
        echo "No key file $KEY_FILE." >&2
        exit 1
    fi
    KEY_FILE=$(cd "$(dirname "$KEY_FILE")" && pwd)/$(basename "$KEY_FILE")
fi
cd "$(dirname "$0")/.."

# A release carries drakkar-host: without it the app cannot connect a server.
if [ -z "$NO_HOST" ]; then
    if [ "${DRAKKAR_HOST_BINARIES:-}" = none ]; then
        echo "DRAKKAR_HOST_BINARIES=none: a release carries drakkar-host. Unset it." >&2
        exit 1
    fi
    if [ -n "${DRAKKAR_HOST_ARCHS:-}" ]; then
        echo "DRAKKAR_HOST_ARCHS=$DRAKKAR_HOST_ARCHS: a release carries drakkar-host for both CPUs. Unset it." >&2
        exit 1
    fi
    if [ "${DRAKKAR_SPARKLE_FEED:-$FEED}" != "$FEED" ]; then
        echo "DRAKKAR_SPARKLE_FEED=$DRAKKAR_SPARKLE_FEED: a release checks $FEED for updates. Unset it." >&2
        exit 1
    fi
    if [ -z "${DRAKKAR_HOST_BINARIES:-}" ] && ! docker info >/dev/null 2>&1; then
        echo "Docker is not running: a release builds drakkar-host in it. Start Docker and run the script again." >&2
        exit 1
    fi
fi

# The tag and the build come from one commit of main (the release skill); a build of another tree is no release.
if [ -z "$NO_HOST$NO_NOTARIZE" ]; then
    branch=$(git symbolic-ref --short -q HEAD || true)
    if [ "$branch" != main ]; then
        echo "A release is built on main, not ${branch:-a detached HEAD}." >&2
        exit 1
    fi
    if [ -n "$(git status --porcelain)" ]; then
        echo "The checkout has uncommitted changes (git status): a release is built from a commit of main." >&2
        exit 1
    fi
fi

# The keychain's key is looked for before the build, which takes minutes; find-generic-password without -w reads no
# secret.
if [ -z "$KEY_FILE" ] && ! security find-generic-password -s https://sparkle-project.org -a ed25519 >/dev/null 2>&1; then
    echo "No updates' signing key in the keychain: generate_keys makes it (once), or pass --ed-key-file." >&2
    exit 1
fi
if [ ! -x "$SIGN_UPDATE" ]; then swift package resolve; fi

# Unset, the Developer ID is the keychain's only one: with none or several, which to sign with is the user's to say.
if [ -z "${DEVELOPER_ID:-}" ]; then
    NAMES=$(security find-identity -v -p codesigning |
        sed -n 's/^.*"\(Developer ID Application: .*\)"$/\1/p' | sort -u)
    if [ -z "$NAMES" ] || [ "$(printf '%s\n' "$NAMES" | wc -l)" -ne 1 ]; then
        echo "No single Developer ID Application identity in the keychain: set DEVELOPER_ID to the one to sign with," >&2
        echo "such as DEVELOPER_ID=\"Developer ID Application: Your Name (TEAMID)\"." >&2
        [ -z "$NAMES" ] || printf 'Found:\n%s\n' "$NAMES" >&2
        exit 1
    fi
    DEVELOPER_ID=$NAMES
fi
# The Developer ID by its hash: codesign refuses a name two certificates share (a renewed one beside the old).
IDENTITY=$(security find-identity -v -p codesigning |
    awk -v name="\"$DEVELOPER_ID\"" 'index($0, name) { print $2; exit }')
if [ -z "$IDENTITY" ]; then
    echo "No valid \"$DEVELOPER_ID\" in the keychain: a release is signed with it (DEVELOPER_ID names another)." >&2
    exit 1
fi
# notarytool's profile is read before the build too; history lists past submissions and uploads nothing.
NOTARY_PROFILE=${NOTARY_PROFILE:-drakkar}
if [ -z "$NO_NOTARIZE" ] && ! xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null; then
    echo "notarytool cannot use the keychain profile $NOTARY_PROFILE: xcrun notarytool store-credentials makes it." >&2
    exit 1
fi

APP=${APP_PATH:-build/release/Drakkar.app}
mkdir -p "$(dirname "$APP")"
APP=$(cd "$(dirname "$APP")" && pwd)/$(basename "$APP")
DMG=$(dirname "$APP")/Drakkar-$VERSION.dmg
# The app and drakkar-host share this build; taken once, so check_host_run.sh asks the binaries for it.
BUILD=$(VERSION=$VERSION sh Scripts/build_name.sh)

# Built for Macs of both CPUs; signed for notarization: Developer ID, hardened runtime, secure timestamp.
export DRAKKAR_UNIVERSAL=1 SIGN_HARDENED=1 SIGN_IDENTITY="$IDENTITY"
if [ -n "$NO_HOST" ]; then
    VERSION=$VERSION DRAKKAR_BUILD=$BUILD APP_PATH=$APP DRAKKAR_HOST_BINARIES=none Scripts/package_app.sh release
else
    VERSION=$VERSION DRAKKAR_BUILD=$BUILD APP_PATH=$APP Scripts/package_app.sh release
    for arch in aarch64 x86_64; do
        if [ ! -s "$APP/Contents/Resources/drakkar-host-$arch.xz" ]; then
            echo "$APP holds no drakkar-host-$arch.xz: a release carries drakkar-host for both CPUs." >&2
            exit 1
        fi
    done
    DRAKKAR_HOST_BUILD=$BUILD Scripts/check_host_run.sh "${DRAKKAR_HOST_BINARIES:-build/host-package}"
fi
codesign --verify --strict --deep "$APP"
# Every Mach-O in the bundle runs on both CPUs: a single one of one CPU stops the app, or a part of it, on the other.
find "$APP" -type f -print | while IFS= read -r file; do
    archs=$(lipo -archs "$file" 2>/dev/null) || continue
    for arch in arm64 x86_64; do
        case " $archs " in
            *" $arch "*) ;;
            *)
                echo "$file is for $archs only, not arm64 and x86_64." >&2
                exit 1
                ;;
        esac
    done
done

PLIST=$APP/Contents/Info.plist
feed=$(/usr/libexec/PlistBuddy -c "Print :SUFeedURL" "$PLIST")
if [ -z "$NO_HOST" ] && [ "$feed" != "$FEED" ]; then
    echo "The app checks $feed for updates, not $FEED: unset DRAKKAR_SPARKLE_FEED for a release." >&2
    exit 1
fi
public_key=$(/usr/libexec/PlistBuddy -c "Print :SUPublicEDKey" "$PLIST")
minimum_system=$(/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" "$PLIST")

# The .dmg holds the app and a link to Applications to drag it onto; Sparkle takes the app out of it.
STAGE=$(mktemp -d "${TMPDIR:-/tmp}/drakkar-dmg.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/$(basename "$APP")"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -quiet -volname "Drakkar $VERSION" -srcfolder "$STAGE" -fs APFS -format UDZO "$DMG"
codesign --sign "$IDENTITY" --timestamp "$DMG"
codesign --verify --strict "$DMG"

# Apple notarizes the .dmg with the app in it, and its ticket is stapled to the .dmg, so Gatekeeper opens it without
# asking even offline.
if [ -n "$NO_NOTARIZE" ]; then
    echo "--no-notarize: $DMG is not notarized, never a release." >&2
else
    # The outcome is read from the result, not the exit code: a rejected upload is a finished submission too.
    RESULT=$STAGE/notary.plist
    xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait --output-format plist >"$RESULT" || true
    status=$(/usr/libexec/PlistBuddy -c "Print :status" "$RESULT" 2>/dev/null || true)
    if [ "$status" != Accepted ]; then
        cat "$RESULT" >&2
        id=$(/usr/libexec/PlistBuddy -c "Print :id" "$RESULT" 2>/dev/null || true)
        echo "Not notarized (${status:-no result}). Apple's reasons:" >&2
        echo "  xcrun notarytool log ${id:-<id>} --keychain-profile $NOTARY_PROFILE" >&2
        exit 1
    fi
    xcrun stapler staple "$DMG"
    xcrun stapler validate "$DMG"
    spctl -a -t open --context context:primary-signature -vv "$DMG"
fi

# Signed last: stapling changes the .dmg, and installed apps check these bytes.
if [ -n "$KEY_FILE" ]; then
    signature=$("$SIGN_UPDATE" -p --ed-key-file "$KEY_FILE" "$DMG")
    "$SIGN_UPDATE" --verify --ed-key-file "$KEY_FILE" "$DMG" "$signature"
else
    signature=$("$SIGN_UPDATE" -p "$DMG")
    "$SIGN_UPDATE" --verify "$DMG" "$signature"
fi
# sign_update checks against the private key's own half; installed apps check against the SUPublicEDKey they carry.
# A key that is not the pair of that one would sign a build no installed Drakkar ever takes.
swift - "$public_key" "$signature" "$DMG" <<'SWIFT'
import CryptoKit
import Foundation

let arguments = CommandLine.arguments
guard let key = Data(base64Encoded: arguments[1]), let signature = Data(base64Encoded: arguments[2]),
    let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: key),
    let file = FileManager.default.contents(atPath: arguments[3]),
    publicKey.isValidSignature(signature, for: file)
else {
    FileHandle.standardError.write(Data("The .dmg's signature does not match the app's SUPublicEDKey: wrong key.\n".utf8))
    exit(1)
}
SWIFT
length=$(stat -f %z "$DMG")

# A test build (--no-host, --no-notarize) is never offered: no entry for the site, no upload command to copy by mistake.
if [ -n "$NO_HOST$NO_NOTARIZE" ]; then
    echo
    echo "Built $DMG ($BUILD): a test build, signed with edSignature $signature. Not for the site or R2."
    exit 0
fi

sha256=$(shasum -a 256 "$DMG" | cut -d' ' -f1)

cat <<DONE

Built $DMG ($BUILD).

The build of the version's entry in the site's src/data/releases.ts (and drop build from the previous version's entry:
R2 keeps only the latest build):
  build: { file: 'Drakkar-$VERSION.dmg', length: $length, edSignature: '$signature', minimumSystemVersion: '$minimum_system' }

Upload it to R2 (wrangler logged in to the account of drakkar.run):
  npx wrangler r2 object put $BUCKET/Drakkar-$VERSION.dmg --file '$DMG' --content-type application/x-apple-diskimage --remote

After the upload, the Homebrew cask (Casks/drakkar.rb in DenoBY/homebrew-tap) gets the new build:
  version "$VERSION"
  sha256 "$sha256"

Once the site offers $VERSION (its appcast.xml names it) and the cask names it too, delete the previous build from R2:
  npx wrangler r2 object delete $BUCKET/Drakkar-<previous version>.dmg --remote
DONE
