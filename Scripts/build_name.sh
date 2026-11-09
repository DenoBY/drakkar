#!/bin/sh
# Prints the build of this checkout, the one string the app and the drakkar-host it carries share:
# VERSION+<commit>, with .dirty for uncommitted changes, or VERSION+local-<UTC time> outside git. A Mac matches its
# servers' host by it exactly, and it names the host's folder on a server, ~/.drakkar-host/bin/<build>/.
#
# Usage: Scripts/build_name.sh   (VERSION=0.1.0; 0.0.0 by default)
set -eu
cd "$(dirname "$0")/.."

version=${VERSION:-0.0.0}
if commit=$(git rev-parse --short=12 HEAD 2>/dev/null); then
    build="$version+$commit"
    [ -z "$(git status --porcelain 2>/dev/null)" ] || build="$build.dirty"
else
    # Each build of a tree outside git is new: the same name for another tree would keep a server's old host. Long
    # enough to be found in drakkar-host by its bytes (Scripts/package_app.sh).
    build="$version+local-$(date -u +%Y%m%d%H%M%S)"
fi
# A folder name on the server, unquoted in a shell line and in a Swift string.
case $build in
    *[!A-Za-z0-9._+-]* | .* | *..*)
        echo "The build $build may hold only letters, digits and . _ + -, and not start with a dot: check VERSION." >&2
        exit 64
        ;;
esac
printf '%s\n' "$build"
