#!/bin/sh
# Runs the end-to-end scenarios on the real app: builds build/DrakkarScenarios.app, runs
# each scenario in its own launch under a scratch root, takes the screenshots
# the scenario asks for (only its window, never the screen) and collects
# report.json, the logs and the pictures in build/scenarios/<name>/.
#
# Usage: Scripts/scenarios.sh [--shots] [name...]   all scenarios when no name is given
#        Scripts/scenarios.sh --list      the scenarios and what each checks
#
# Pictures only with --shots: screencapture needs Screen Recording for the app the script
# runs in, and macOS asks for it again after each rebuild of an ad-hoc signed Drakkar; its
# prompt takes the window's key and closes the scenario's menus.
#
# Needs the window server: run it outside any sandbox. Exits 1 when a scenario
# fails, 2 when the scenarios cannot run at all.
set -u
# Under `git bisect run` in a linked worktree (or a git hook) GIT_DIR names this checkout's git
# directory: every git of the app and the probes would use it, and the scenario's `git init` and
# first commit would land in this repository instead of the scratch one.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
# Run from a Drakkar tab, the scenario's app would inherit its hook address and token and reach
# the running app.
for name in $(env | sed -n 's/^\(DRAKKAR_[A-Za-z0-9_]*\)=.*/\1/p'); do unset "$name"; done
cd "$(dirname "$0")/.." || exit 2
here=$(pwd)

# Never build/Drakkar.app: the user's Drakkar may run from it, and a bundle with another id and
# signature in its place loses its Screen Recording permission.
app=build/DrakkarScenarios.app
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
if APP_PATH=$app APP_NAME="Drakkar Scenarios" BUNDLE_ID=dev.drakkar.scenarios \
    Scripts/package_app.sh debug >build/scenarios-build.log 2>&1; then
    echo ok
else
    echo FAILED
    tail -20 build/scenarios-build.log
    exit 2
fi

shots=0
names=""
for arg in "$@"; do
    if [ "$arg" = "--shots" ]; then shots=1; else names="$names $arg"; fi
done
# shellcheck disable=SC2086 # one name per word, none with spaces
set -- $names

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
pid=""

# Ends the programs the scenario started itself and listed in <root>/children, one
# "pid<TAB>program" a line, once the app is gone: a second launch of the app must never
# outlive it. A pid is ended only while it still runs the program written next to it. Newest
# first, as the app ends them: the second launch goes before the keeper of the lock it must
# never take.
end_children() {
    [ -f "$root/children" ] || return 0
    tail -r "$root/children" | while IFS="$(printf '\t')" read -r child program; do
        case $child in '' | *[!0-9]*) continue ;; esac
        command=$(ps -o command= -p "$child" 2>/dev/null)
        case $command in
        "$program" | "$program "*) kill -9 "$child" 2>/dev/null ;;
        esac
    done
}

# Stops the running app and its children: SIGTERM, up to 3 s, then SIGKILL. The children
# go first, while they are still the app's: once it is gone they belong to launchd.
stop_app() {
    [ -n "$pid" ] || return 0
    pkill -TERM -P "$pid" 2>/dev/null
    kill "$pid" 2>/dev/null
    waited=0
    while kill -0 "$pid" 2>/dev/null && [ "$waited" -lt 15 ]; do
        sleep 0.2
        waited=$((waited + 1))
    done
    pkill -KILL -P "$pid" 2>/dev/null
    kill -9 "$pid" 2>/dev/null
    wait "$pid" 2>/dev/null
    pid=""
    end_children
}

# Ctrl-C, kill or any exit: no app left with its windows up, no root left behind. Only a root
# that carries the harness marker is removed.
clean_up() {
    stop_app
    end_children
    if [ -e "$root/.drakkar-harness" ]; then rm -rf "$root"; fi
}
trap clean_up EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Takes the pictures the running scenario asked for: <n>-<name>.request holds
# the window number, the picture goes next to it as <n>-<name>.png. When screencapture
# fails, <n>-<name>.failed holds its error, so the scenario stops waiting at once: while
# it waits its menus stay open, and a permission prompt would take the window's key.
take_shots() {
    for request in "$root"/shots/*.request; do
        [ -e "$request" ] || continue
        window=$(tr -d '[:space:]' <"$request")
        stem=${request%.request}
        rm -f "$request"
        # Only a window number: anything else could make screencapture take more than one window.
        case $window in
        '' | *[!0-9]*)
            echo "Screenshot request $request is not a window number: $window" >"$stem.error"
            ;;
        *)
            if screencapture -l "$window" -o -x -t png "$stem.partial.png" 2>"$stem.error"; then
                mv "$stem.partial.png" "$stem.png"
                rm -f "$stem.error"
                continue
            fi
            [ -s "$stem.error" ] || echo "screencapture failed without a message" >"$stem.error"
            rm -f "$stem.partial.png"
            ;;
        esac
        cat "$stem.error" >>"$1"
        # Renamed whole: the scenario must never read half a message.
        mv "$stem.error" "$stem.failed"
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
        DRAKKAR_SCENARIO_SHOTS="$shots" \
        DRAKKAR_FAKE_CLAUDE="$fake_claude" \
        GIT_CONFIG_GLOBAL=/dev/null \
        GIT_CONFIG_NOSYSTEM=1 \
        "$binary") >"$out/stdout.log" 2>"$out/stderr.log" &
    pid=$!
    while kill -0 "$pid" 2>/dev/null; do
        [ "$shots" = 1 ] && take_shots "$out/stderr.log"
        if [ $(($(date +%s) - started)) -ge "$time_limit" ]; then
            echo "SCENARIO $name FAIL step=launch: stopped after $time_limit s" >>"$out/stdout.log"
            stop_app
            break
        fi
        sleep 0.2
    done
    if [ -n "$pid" ]; then
        wait "$pid" 2>/dev/null
        status=$?
        pid=""
    else
        status=1
    fi
    # An app that crashed or was killed could not end them itself.
    end_children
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

total=$#
echo
printf '%s' "$summary"
echo "$((total - failed)) of $total passed; reports and screenshots in $results/"
if [ "$failed" -eq 0 ]; then exit 0; else exit 1; fi
