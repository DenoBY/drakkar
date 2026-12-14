#!/bin/sh
# The promo films of Drakkar, from the shoot to the finished files in <folder>:
#   promo.mp4              the edited film, 1920×1200, with its end card, silent
#   promo-music.mp4        with the music under the clicks and key taps
#   promo-clicks-only.mp4  with the clicks and key taps alone
#   readme-full.mp4        promo-music with its sound at 128 kbps, to stay under 9.5 MB for the README and the site
# and promo-sheet.png, twelve frames of the film to look over.
#
# The shoot is the scenario promo: one take of the real app with replayed Claude Code sessions (Scripts/replay-claude.py
# with Scripts/replay/promo.py) into <folder>/take: promo.mp4, the window at twice its size, and promo.timeline.json,
# its beats, clicks, keys and the README's cut. The edit is made by hand in Scripts/promo (cuts, holds, pauses, captions,
# the typing's frames) and carried onto the take by Scripts/promo/carry.py. A shoot takes a few minutes, the edit two.
#
# Usage: Scripts/promo.sh [--take <folder with promo.mp4 and promo.timeline.json>] <folder>
#   --take  no shoot: edits that take again
#
# Shoot outside the sandbox, with Screen Recording for the terminal. The demo projects live in ~/Projects (bookmarks,
# api, .worktrees, scratch) for paths that read as on any Mac; they are removed after the shoot, however it ends.
set -u
cd "$(dirname "$0")/.."

usage() {
    echo "Usage: Scripts/promo.sh [--take <folder>] <folder>" >&2
    exit 2
}
take=""
if [ "${1:-}" = --take ]; then
    [ $# -ge 2 ] || usage
    take=$2
    shift 2
fi
out=${1:-}
[ -n "$out" ] || usage
mkdir -p "$out" || exit 2

# The demo projects, their workspaces and the empty folders of the docs live in ~/Projects for paths that read as on any
# Mac: the scenarios' app removes them however the run ends, only what carries the run's marker, and of
# ~/Projects/.worktrees only the run's own workspaces.
clear_demo() {
    binary=build/DrakkarScenarios.app/Contents/MacOS/Drakkar
    [ ! -x "$binary" ] || DRAKKAR_HARNESS=scenario DRAKKAR_SCENARIO=--clear-demo "$binary"
}

if [ -z "$take" ]; then
    take=$out/take
    mkdir -p "$take" || exit 2
    trap clear_demo EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    # The run's root in /tmp: nothing in the film names the user's own folders.
    WINDOW_RECORDING_FPS=24 WINDOW_RECORDING_BITRATE=24000000 TMPDIR=/tmp Scripts/scenarios.sh --shots promo
    status=$?
    for file in build/scenarios/promo/[0-9]*-promo.mp4 build/scenarios/promo/[0-9]*-promo.timeline.json; do
        [ -e "$file" ] || continue
        name=${file##*/}
        cp "$file" "$take/${name#*-}"
    done
    clear_demo
    trap - EXIT
    [ "$status" = 0 ] || exit "$status"
fi
if [ ! -e "$take/promo.mp4" ] || [ ! -e "$take/promo.timeline.json" ]; then
    echo "No promo.mp4 and promo.timeline.json in $take" >&2
    exit 1
fi

tools=build/promo
mkdir -p "$tools" || exit 2
for tool in polish music mux; do
    if [ ! -x "$tools/$tool" ] || [ "Scripts/promo/$tool.swift" -nt "$tools/$tool" ]; then
        swiftc -O -target arm64-apple-macos26.0 "Scripts/promo/$tool.swift" -o "$tools/$tool" || exit 2
    fi
done
work=$(mktemp -d) || exit 2
trap 'rm -rf "$work"' EXIT

python3 Scripts/promo/carry.py "$take/promo.timeline.json" "$work/edit.json" "$work/sync.json" || exit 1
# 1.6 Mbps: readme-full stays under 9.5 MB, its text as sharp as at a higher rate.
"$tools/polish" promo "$take/promo.mp4" "$work/edit.json" "$out/promo.mp4" "$out/promo-sheet.png" 1600000 \
    >"$work/polish.log"
status=$?
cat "$work/polish.log"
[ "$status" = 0 ] || exit 1
seconds=$(sed -n 's/^promo: \([0-9.]*\) s,.*/\1/p' "$work/polish.log")
# The music's drop lands on the merge: where its beat starts in the finished film, after the pauses before it.
drop=$(python3 -c '
import json, sys
edit = json.load(open(sys.argv[1]))
start = next(b["start"] for b in edit["beats"] if b["name"] == "merge")
print(round(start + sum(s for at, s in edit.get("pauses", []) if start >= at), 3))
' "$work/edit.json") || exit 1

python3 Scripts/promo/sfx.py "$work/edit.json" "$work/sync.json" "$seconds" "$work/clicks.wav" || exit 1
"$tools/music" "$seconds" "$drop" "$work/music.wav" "$work/clicks.wav" "$work/mix.wav" || exit 1
afconvert -f m4af -d aac -b 192000 "$work/clicks.wav" "$work/clicks.m4a" || exit 1
afconvert -f m4af -d aac -b 192000 "$work/mix.wav" "$work/mix.m4a" || exit 1
afconvert -f m4af -d aac -b 128000 "$work/mix.wav" "$work/mix128.m4a" || exit 1
"$tools/mux" "$out/promo.mp4" "$work/mix.m4a" "$out/promo-music.mp4" || exit 1
"$tools/mux" "$out/promo.mp4" "$work/clicks.m4a" "$out/promo-clicks-only.mp4" || exit 1
"$tools/mux" "$out/promo.mp4" "$work/mix128.m4a" "$out/readme-full.mp4" || exit 1
ls -l "$out"/promo.mp4 "$out"/promo-music.mp4 "$out"/promo-clicks-only.mp4 "$out"/readme-full.mp4
