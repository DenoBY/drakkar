#!/bin/sh
# Builds this checkout as "Drakkar Dev" (debug) and runs it beside the Drakkar in /Applications: its own name, bundle
# id and data folder, so it never opens the other one's projects, settings or windows. Quits a Dev copy that is
# running first, never the other Drakkar.
# Usage: Scripts/dev.sh [--servers] [--no-launch]
#   --servers    carry drakkar-host (built with Docker), so Dev can connect servers; without it, none
#   --no-launch  build only
#   DRAKKAR_DEV_SUPPORT_DIR  the data folder, ~/Library/Application Support/Drakkar Dev by default
set -eu
cd "$(dirname "$0")/.."

APP_NAME="Drakkar Dev"
BUNDLE_ID=dev.drakkar.dev
APP_PATH="build/Drakkar Dev.app"
SUPPORT_DIR=${DRAKKAR_DEV_SUPPORT_DIR:-$HOME/Library/Application Support/Drakkar Dev}

SERVERS=
LAUNCH=1
for arg in "$@"; do
    case $arg in
        --servers) SERVERS=1 ;;
        --no-launch) LAUNCH= ;;
        *)
            echo "Usage: Scripts/dev.sh [--servers] [--no-launch]" >&2
            exit 64
            ;;
    esac
done

# Drakkar listens on <data folder>/instance.sock, and a Unix socket path holds at most 103 bytes.
if [ $((${#SUPPORT_DIR} + 14)) -gt 103 ]; then
    echo "The data folder $SUPPORT_DIR is too long for its socket: pick a shorter DRAKKAR_DEV_SUPPORT_DIR." >&2
    exit 64
fi

if [ -n "$SERVERS" ]; then
    HOST_BINARIES=${DRAKKAR_HOST_BINARIES:-}
else
    HOST_BINARIES=none
fi
APP_PATH=$APP_PATH APP_NAME=$APP_NAME BUNDLE_ID=$BUNDLE_ID DRAKKAR_HOST_BINARIES=$HOST_BINARIES \
    sh Scripts/package_app.sh debug

[ -n "$LAUNCH" ] || exit 0

# The Dev copy by its bundle: the Drakkar in /Applications runs the same executable name from another one.
BINARY="$(pwd)/$APP_PATH/Contents/MacOS/Drakkar"
dev_pids() {
    ps -axww -o pid=,command= | awk -v binary="$BINARY" '{
        command = substr($0, index($0, $2))
        if (command == binary || index(command, binary " ") == 1) print $1
    }'
}
if [ -n "$(dev_pids)" ]; then
    osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
    waited=0
    while [ -n "$(dev_pids)" ]; do
        if [ $waited -ge 20 ]; then
            echo "Drakkar Dev did not quit in 10 s: stopping it." >&2
            # shellcheck disable=SC2046 # one pid per word
            kill $(dev_pids) 2>/dev/null || true
            sleep 1
            break
        fi
        sleep 0.5
        waited=$((waited + 1))
    done
fi

mkdir -p "$SUPPORT_DIR"
open --env "DRAKKAR_SUPPORT_DIR=$SUPPORT_DIR" "$APP_PATH"
echo "Drakkar Dev is running with its data in $SUPPORT_DIR"
