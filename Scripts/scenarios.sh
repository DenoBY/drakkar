#!/bin/sh
# Runs the end-to-end scenarios on the real app: builds build/Drakkar.app, runs
# each scenario in its own launch under a scratch root, takes the screenshots
# the scenario asks for (only its window, never the screen) and collects
# report.json, the logs and the pictures in build/scenarios/<name>/.
#
# Usage: Scripts/scenarios.sh [name...]   all scenarios when no name is given
#        Scripts/scenarios.sh --list      the scenarios and what each checks
#
# Needs the window server: run it outside any sandbox. Exits 1 when a scenario
# fails, 2 when the scenarios cannot run at all.
set -u
cd "$(dirname "$0")/.." || exit 2
here=$(pwd)

app=build/Drakkar.app
binary=$here/$app/Contents/MacOS/Drakkar
results=build/scenarios
fake_claude=$here/Scripts/fake-claude.sh
windows_tool=build/scenario-windows
# The app gives up on its own after 120 s; this only catches a launch that hangs.
time_limit=${SCENARIO_TIME_LIMIT:-180}

listing() {
    DRAKKAR_HARNESS=scenario DRAKKAR_SCENARIO=--list "$1"
}

if [ "${1:-}" = "--list" ]; then
    swift build --product Drakkar >/dev/null || exit 2
    listing "$(swift build --show-bin-path)/Drakkar"
    exit 0
fi

mkdir -p build "$results"
if [ ! -x "$windows_tool" ] || [ Scripts/scenario_windows.swift -nt "$windows_tool" ]; then
    swiftc -O Scripts/scenario_windows.swift -o "$windows_tool" || exit 2
fi
if [ "$("$windows_tool")" = 0 ]; then
    echo "No window is on screen: this looks like a sandbox, where the app's windows never appear." >&2
    echo "Run Scripts/scenarios.sh outside the sandbox." >&2
    exit 2
fi

printf 'Building %s… ' "$app"
if BUNDLE_ID=dev.drakkar.scenarios Scripts/package_app.sh debug >build/scenarios-build.log 2>&1; then
    echo ok
else
    echo FAILED
    tail -20 build/scenarios-build.log
    exit 2
fi

known=$(listing "$binary" | cut -f1)
if [ $# -eq 0 ]; then
    # shellcheck disable=SC2086 # one name per line, none with spaces
    set -- $known
fi
for name in "$@"; do
    if ! printf '%s\n' "$known" | grep -qx "$name"; then
        echo "No scenario named $name; there are: $(echo $known)" >&2
        exit 2
    fi
done

# Short: the data folder's Unix socket path must stay within 103 bytes.
tmp=${TMPDIR:-/tmp}
root=$(mktemp -d "${tmp%/}/ds-XXXXXXXX") || exit 2
touch "$root/.drakkar-harness"

# Takes the pictures the running scenario asked for: <n>-<name>.request holds
# the window number, the picture goes next to it as <n>-<name>.png.
take_shots() {
    for request in "$root"/shots/*.request; do
        [ -e "$request" ] || continue
        window=$(cat "$request")
        stem=${request%.request}
        if screencapture -l "$window" -o -x -t png "$stem.partial.png" 2>>"$1"; then
            mv "$stem.partial.png" "$stem.png"
        fi
        rm -f "$request"
    done
}

failed=0
summary=""
for name in "$@"; do
    out=$results/$name
    rm -rf "$out"
    mkdir -p "$out"
    started=$(date +%s)
    # From /, not a repository: a first launch opens the repository it starts in.
    (cd / && exec env \
        DRAKKAR_HARNESS=scenario \
        DRAKKAR_SCENARIO="$name" \
        DRAKKAR_SCENARIO_ROOT="$root" \
        DRAKKAR_FAKE_CLAUDE="$fake_claude" \
        GIT_CONFIG_GLOBAL=/dev/null \
        GIT_CONFIG_NOSYSTEM=1 \
        "$binary") >"$out/stdout.log" 2>"$out/stderr.log" &
    pid=$!
    while kill -0 "$pid" 2>/dev/null; do
        take_shots "$out/stderr.log"
        if [ $(($(date +%s) - started)) -ge "$time_limit" ]; then
            echo "SCENARIO $name FAIL step=launch: killed after $time_limit s" >>"$out/stdout.log"
            kill -9 "$pid" 2>/dev/null
            break
        fi
        sleep 0.2
    done
    wait "$pid" 2>/dev/null
    status=$?
    seconds=$(($(date +%s) - started))
    cp "$root/report.json" "$out/" 2>/dev/null
    for picture in "$root"/shots/*.png; do
        [ -e "$picture" ] && cp "$picture" "$out/"
    done
    outcome=$(grep '^SCENARIO ' "$out/stdout.log" | tail -1)
    if [ "$status" -eq 0 ] && [ "$outcome" = "SCENARIO $name PASS" ]; then
        line="PASS  $name (${seconds} s)"
    else
        failed=$((failed + 1))
        line="FAIL  $name (${seconds} s, exit $status): ${outcome:-no outcome line, see $out/stderr.log}"
    fi
    echo "$line"
    summary="$summary$line
"
done

# Everything the runs left is inside the root, which carries the harness marker.
[ -e "$root/.drakkar-harness" ] && rm -rf "$root"

total=$#
echo
printf '%s' "$summary"
echo "$((total - failed)) of $total passed; reports and screenshots in $results/"
[ "$failed" -eq 0 ]
