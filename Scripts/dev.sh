#!/bin/sh
# Builds this checkout as "Drakkar Dev" (debug) and runs it beside the Drakkar in /Applications: its own name, bundle
# id and data folder, so it never opens the other one's projects, settings or windows. Quits this checkout's Dev copy
# first, never the other Drakkar; refuses while another checkout's Dev runs on the same data folder.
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
# Pids of the Drakkar Dev copies of every checkout, one "pid<TAB>binary" a line.
all_dev_pids() {
    ps -axww -o pid=,command= | awk -v suffix="/$APP_NAME.app/Contents/MacOS/Drakkar" '{
        command = substr($0, index($0, $2))
        cut = index(command, suffix)
        ends = length(command) == cut + length(suffix) - 1 || substr(command, cut + length(suffix), 1) == " "
        if (substr(command, 1, 1) == "/" && cut > 0 && ends)
            print $1 "\t" substr(command, 1, cut + length(suffix) - 1)
    }'
}
dev_pids() {
    all_dev_pids | awk -F '\t' -v binary="$BINARY" '$2 == binary { print $1 }'
}

# A Dev copy of another checkout on the same data folder would take this one's folders, and this one would leave at
# once: it is not this script's to quit.
all_dev_pids | while IFS="$(printf '\t')" read -r pid binary; do
    [ "$binary" != "$BINARY" ] || continue
    case " $(ps -E -ww -o command= -p "$pid" 2>/dev/null) " in
    *" DRAKKAR_SUPPORT_DIR=$SUPPORT_DIR "*)
        echo "Drakkar Dev of another checkout runs on $SUPPORT_DIR: ${binary%/Contents/MacOS/Drakkar}. Quit it first." >&2
        exit 1
        ;;
    esac
done || exit 1

if [ -n "$(dev_pids)" ]; then
    # By its path: by bundle id AppleScript may pick another checkout's Dev.
    osascript -e "tell application \"$(pwd)/$APP_PATH\" to quit" >/dev/null 2>&1 || true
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
# A launch that finds another Drakkar on its data folder hands it the folders and leaves: only a copy still running
# a moment later is this build.
waited=0
until [ -n "$(dev_pids)" ] || [ $waited -ge 20 ]; do
    sleep 0.5
    waited=$((waited + 1))
done
sleep 2
if [ -z "$(dev_pids)" ]; then
    echo "Drakkar Dev did not stay running: another Drakkar on $SUPPORT_DIR may have taken it over." >&2
    exit 1
fi
echo "Drakkar Dev is running with its data in $SUPPORT_DIR"
