#!/bin/sh
# Packs Drakkar.app into the installer .dmg: a volume named Drakkar whose icon is the system's disk with the mark on
# it, and whose window shows the app and a link to Applications on the artwork of assets/installer. The layout is the
# ready-made window.DS_Store, so Finder is not driven here; the file finds the artwork and the items by name, so the
# volume, Drakkar.app, Applications and .background/background.tiff keep theirs. Signs nothing.
#
# Usage: Scripts/package_dmg.sh <Drakkar.app> <file.dmg>
set -eu

if [ $# -ne 2 ]; then
    echo "Usage: Scripts/package_dmg.sh <Drakkar.app> <file.dmg>" >&2
    exit 64
fi
APP=$1
DMG=$2
if [ ! -f "$APP/Contents/Info.plist" ]; then
    echo "No app at $APP." >&2
    exit 1
fi
ASSETS=$(cd "$(dirname "$0")/../assets" && pwd)

WORK=$(mktemp -d "${TMPDIR:-/tmp}/drakkar-dmg.XXXXXX")
VOLUME=$WORK/volume
mounted=
cleanup() {
    if [ -n "$mounted" ]; then hdiutil detach -quiet -force "$VOLUME" || return 0; fi
    rm -rf "$WORK"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

mkdir -p "$WORK/content/.background"
ditto "$APP" "$WORK/content/Drakkar.app"
ln -s /Applications "$WORK/content/Applications"
cp "$ASSETS/installer/background.tiff" "$WORK/content/.background/background.tiff"
cp "$ASSETS/installer/window.DS_Store" "$WORK/content/.DS_Store"
swift "$ASSETS/../Scripts/volume_icon.swift" "$ASSETS/installer/disk-mark.svg" "$WORK/volume.iconset"
iconutil -c icns "$WORK/volume.iconset" -o "$WORK/content/.VolumeIcon.icns"
hdiutil create -quiet -volname Drakkar -srcfolder "$WORK/content" -fs APFS -format UDRW "$WORK/stage.dmg"

# The flag that gives the volume its own icon is the volume's, which hdiutil does not take from the folder.
hdiutil attach -quiet -nobrowse -noautoopen -mountpoint "$VOLUME" "$WORK/stage.dmg"
mounted=1
xcrun SetFile -a C "$VOLUME"
# Spotlight may hold a fresh volume for a moment.
tries=5
until hdiutil detach -quiet "$VOLUME"; do
    tries=$((tries - 1))
    [ $tries -gt 0 ] || exit 1
    sleep 2
done
mounted=

rm -f "$DMG"
hdiutil convert -quiet "$WORK/stage.dmg" -format UDZO -o "$DMG"
hdiutil verify -quiet "$DMG"
