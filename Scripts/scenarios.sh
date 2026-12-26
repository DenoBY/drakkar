#!/bin/sh
# Runs the end-to-end scenarios on the real app: builds build/DrakkarScenarios.app, runs
# each scenario in its own launch under a scratch root, takes the screenshots
# the scenario asks for (only its window, never the screen) and collects
# report.json, the logs and the pictures in build/scenarios/<name>/.
#
# Usage: Scripts/scenarios.sh [--shots] [name...]   all scenarios when no name is given
#        Scripts/scenarios.sh [--shots] [--dry-run] --changed [base]
#            the scenarios that cover the files changed since base (develop by default), committed or
#            not; a change to shared code runs them all, one outside the app code runs none
#        Scripts/scenarios.sh [--shots] [--dry-run] --quick [base]
#            the main scenarios (Scenarios.alwaysInQuickRun) and those that cover the files changed since base; a change to
#            shared code runs no more than that
#        Scripts/scenarios.sh [--shots] [--dry-run] --block <block>   the scenarios of one block
#        Scripts/scenarios.sh --list      name, block, summary and covered paths of each scenario
#
# --dry-run prints what would run and why, and runs nothing. Each scenario declares its block and
# the paths it covers in its Scenario; the shared paths are Scenarios.shared.
#
# A scenario of several launches runs the app again on the same root while the launch before ends with
# "SCENARIO <name> RELAUNCH". One that needs a server gets a Linux server in Docker of its own
# (Scripts/scenario_server.sh), torn down after it; the app then carries drakkar-host of this build for the
# Docker CPU (Scripts/build_host.sh, minutes the first time) and reads the server's ssh config instead of
# ~/.ssh/config (DRAKKAR_SSH_CONFIG).
#
# Pictures only with --shots: screencapture needs Screen Recording for the app the script
# runs in, and macOS asks for it again after each rebuild of an ad-hoc signed Drakkar; its
# prompt takes the window's key and closes the scenario's menus.
#
# A scenario that passed on exactly these files is skipped, unless --force, DRAKKAR_FORCE=1 or --shots
# (Scripts/passed_runs.sh). The app's build waits its turn in the Mac's queue of heavy runs (Scripts/machine_lock.sh).
#
# Needs the window server: run it outside any sandbox. Exits 1 when a scenario
# fails, 2 when the scenarios cannot run at all.
set -u
invocation="Scripts/scenarios.sh $*"
passed_force=${DRAKKAR_FORCE:-0}
# Under `git bisect run` in a linked worktree (or a git hook) GIT_DIR names this checkout's git
# directory: every git of the app and the probes would use it, and the scenario's `git init` and
# first commit would land in this repository instead of the scratch one.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
# Run from a Drakkar tab, the scenario's app would inherit its hook address and token and reach the running app;
# the agents' own variables (CLAUDE_CONFIG_DIR, ANTHROPIC_API_KEY, CODEX_HOME, those of a session this runs in) would point an
# agent it starts at the user's config and account.
for name in $(env | sed -En 's/^((DRAKKAR|CLAUDE|ANTHROPIC|CODEX|OPENAI)_[A-Za-z0-9_]*|CLAUDECODE)=.*/\1/p'); do unset "$name"; done
cd "$(dirname "$0")/.." || exit 2
here=$(pwd)

# Never build/Drakkar.app: the user's Drakkar may run from it, and a bundle with another id and
# signature in its place loses its Screen Recording permission.
app=build/DrakkarScenarios.app
binary=$here/$app/Contents/MacOS/Drakkar
results=build/scenarios
fake_claude=$here/Scripts/fake-claude.sh
windows_tool=build/scenario-windows
recording_tool=build/window-recording
# The app gives up on its own past the scenario's limit (the listing's sixth column); this only catches a launch
# that hangs, a minute later.
hang_margin=60
# SCENARIO_LOCALE=<id> runs the app in that locale (-AppleLocale) instead of the Mac's: numbers and dates in the
# pictures read the same on any Mac.
locale=${SCENARIO_LOCALE:-}

listing() {
    DRAKKAR_HARNESS=scenario DRAKKAR_SCENARIO=--list "$1"
}

# The binary of `swift build`: enough to list the scenarios and plan a run, without the app bundle.
built_binary() {
    swift build --product Drakkar >/dev/null || exit 2
    echo "$(swift build --show-bin-path)/Drakkar"
}

if [ "${1:-}" = "--list" ]; then
    listing "$(built_binary)" || exit 2
    exit 0
fi

shots=0
dry_run=0
mode=names
base=develop
block=""
names=""
while [ $# -gt 0 ]; do
    case $1 in
    --shots) shots=1 ;;
    --dry-run) dry_run=1 ;;
    --force) passed_force=1 ;;
    --changed | --quick)
        mode=changed
        request=$1
        case ${2:-} in '' | -*) ;; *) base=$2 && shift ;; esac
        ;;
    --block)
        mode=block
        block=${2:-}
        [ -n "$block" ] || { echo "--block needs a block name" >&2 && exit 2; }
        shift
        ;;
    -*) echo "Unknown option $1" >&2 && exit 2 ;;
    *) names="$names $1" ;;
    esac
    shift
done
if [ "$mode" != names ] && [ -n "$names" ]; then
    echo "Scenario names go without --changed, --quick and --block:$names" >&2
    exit 2
fi

# Files changed since base: committed on this branch, staged, unstaged and new. Both sides of a
# rename: a scenario may cover either.
changed_files() {
    if ! git rev-parse --verify --quiet "$base^{commit}" >/dev/null; then
        echo "No commit $base to compare with" >&2
        exit 2
    fi
    {
        git diff --name-only --no-renames "$base...HEAD" || exit 2
        git diff --name-only --no-renames HEAD || exit 2
        git ls-files --others --exclude-standard
    } | sort -u
}

case $mode in
changed)
    plan_binary=$(built_binary) || exit 2
    files=$(changed_files) || exit 2
    plan=$(printf '%s\n' "$files" | DRAKKAR_HARNESS=scenario DRAKKAR_SCENARIO=$request "$plan_binary") || exit 2
    echo "Files changed since $base: $(printf '%s' "$files" | grep -c .)"
    # A shared change gives every scenario the same reason: it is printed once.
    printf '%s\n' "$plan" | awk -F '\t' '
        $1 == "run" && $3 ~ /^shared / {
            if (!told) print "every scenario <- " $3
            told = 1
            printf "run   %s\n", $2
            next
        }
        $1 == "run" { printf "run   %s  <- %s\n", $2, $3; next }
        $1 == "none" { printf "nothing to run: %s\n", $2; next }
        { print }'
    names=$(printf '%s\n' "$plan" | awk -F '\t' '$1 == "run" { print $2 }')
    [ -n "$names" ] || exit 0
    ;;
block)
    rows=$(listing "$(built_binary)") || exit 2
    names=$(printf '%s\n' "$rows" | awk -F '\t' -v block="$block" '$2 == block && $5 !~ /manual/ { print $1 }')
    if [ -z "$names" ]; then
        echo "No scenario in block $block; blocks: $(printf '%s\n' "$rows" | cut -f2 | sort -u | tr '\n' ' ')" >&2
        exit 2
    fi
    for name in $names; do echo "run   $name  <- block $block"; done
    ;;
esac
if [ "$dry_run" = 1 ]; then
    if [ "$mode" = names ]; then
        for name in ${names:-$(listing "$(built_binary)" | awk -F '\t' '$5 !~ /manual/ { print $1 }')}; do echo "run   $name"; done
    fi
    exit 0
fi

# shellcheck disable=SC2086 # one name per word, none with spaces
set -- $names

rows=$(listing "$(built_binary)") || exit 2
known=$(printf '%s\n' "$rows" | cut -f1)
if [ $# -eq 0 ]; then
    # Every scenario but the manual ones (site-shots): those go by name only.
    # shellcheck disable=SC2046 # one name per line, none with spaces
    set -- $(printf '%s\n' "$rows" | awk -F '\t' '$5 !~ /manual/ { print $1 }')
fi
for name in "$@"; do
    if ! printf '%s\n' "$known" | grep -qx "$name"; then
        echo "No scenario named $name; there are: $(echo $known)" >&2
        exit 2
    fi
done

# shellcheck source=Scripts/passed_runs.sh
. Scripts/passed_runs.sh
passed_part() {
    echo "scenario:$1${locale:+:$locale}"
}
# A run with pictures is run for them.
if [ "$shots" = 0 ]; then
    passed_basis
    kept=""
    for name in "$@"; do
        if seen=$(passed_skip "$(passed_part "$name")"); then
            echo "skip  $name: passed on exactly these files already, $seen"
        else
            kept="$kept $name"
            passed_forget "$(passed_part "$name")"
        fi
    done
    [ "$kept" = " $*" ] || echo "Scripts/scenarios.sh --force runs the skipped ones again."
    # shellcheck disable=SC2086 # one name per word, none with spaces
    set -- $kept
    [ $# -gt 0 ] || exit 0
fi

# One run at a time on this Mac, whichever checkout it is from: every run's app is dev.drakkar.scenarios,
# and two of them take the front from each other (second-launch brings forward whichever Launch Services
# finds), which closes the other's menus. A run waits for the one going.
# shellcheck source=Scripts/machine_lock.sh
. Scripts/machine_lock.sh
# The scenario lock comes before a place in the queue of heavy runs: a run holding a place that waited here for one
# waiting for the queue would wait forever.
if heavy_held_above; then
    echo "Run Scripts/scenarios.sh on its own, not under a heavy run (Scripts/heavy.sh, Scripts/check.sh)." >&2
    exit 2
fi
scenarios_lock=$(locks_folder)/drakkar-scenarios.lock
release_lock() {
    release_heavy
    release_lock_folder "$scenarios_lock"
}
trap release_lock EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
wait_for_lock "another scenario run" "$invocation" "$scenarios_lock"

mkdir -p build "$results"
if [ ! -x "$windows_tool" ] || [ Scripts/scenario_windows.swift -nt "$windows_tool" ]; then
    swiftc -O Scripts/scenario_windows.swift -o "$windows_tool" || exit 2
fi
if [ "$shots" = 1 ] && { [ ! -x "$recording_tool" ] || [ Scripts/window_recording.swift -nt "$recording_tool" ]; }; then
    swiftc -O -target arm64-apple-macos26.0 Scripts/window_recording.swift -o "$recording_tool" || exit 2
fi
# Without Screen Recording for the app this script runs in, screencapture and a film would make macOS ask on the
# user's screen: the pictures and films are skipped instead, the scenarios' own drawings of their windows kept.
can_capture=no
if [ "$shots" = 1 ]; then
    can_capture=$("$recording_tool" --can-capture)
    [ "$can_capture" = yes ] || echo "No Screen Recording for this terminal: pictures and films are skipped." >&2
fi
if [ "$("$windows_tool")" = 0 ]; then
    echo "No window is on screen: this looks like a sandbox, where the app's windows never appear." >&2
    echo "Run Scripts/scenarios.sh outside the sandbox." >&2
    exit 2
fi
if [ "$("$windows_tool" --locked)" = yes ]; then
    echo "The screen is locked: no scenario window shows on it. Unlock the Mac and run again." >&2
    exit 2
fi
# No display sleep or idle lock while the scenarios run: they and their pictures need the window
# on screen, and a wheel scroll lands on the screen's next frame, which an unlit display never draws.
# -u lights a display already off, -d keeps it lit; -w ends caffeinate with this script, however it
# exits; a lock by hand still locks.
caffeinate -d -u -w $$ &

# What a scenario needs besides the app, the listing's fifth column, words apart: "server", "manual" (by name only).
needs() {
    printf '%s\n' "$rows" | awk -F '\t' -v name="$1" '$1 == name { print $5 }'
}

# The seconds a launch of the scenario may take before it is stopped.
time_limit() {
    printf '%s\n' "$rows" | awk -F '\t' -v name="$1" -v margin="$hang_margin" '$1 == name { print $6 + margin }'
}

queue_heavy "$invocation"
trap release_lock EXIT

# Without a scenario that reaches a server the app goes without drakkar-host, which takes Docker minutes to
# build. With one, it carries the host of this build for the CPU Docker runs, the server's.
host_binaries=none
host_archs=""
host_failure=""
# Taken once, for the host and the app both: a change to the checkout while the host builds would part them.
host_build=$(sh Scripts/build_name.sh) || exit 2
for name in "$@"; do
    case " $(needs "$name") " in *" server "*) ;; *) continue ;; esac
    # The CPU of Docker's own Linux, the server's: a shell under Rosetta would say x86_64 of this Mac.
    case $(docker version --format '{{.Server.Arch}}' 2>/dev/null) in
    arm64 | aarch64) host_archs=aarch64 ;;
    amd64 | x86_64) host_archs=x86_64 ;;
    *)
        host_failure="Docker does not run: no server for the scenario"
        break
        ;;
    esac
    printf 'Building drakkar-host for %s… ' "$host_archs"
    if DRAKKAR_HOST_BUILD=$host_build DRAKKAR_HOST_OUT=build/scenario-host \
        Scripts/build_host.sh "$host_archs" >build/scenarios-host.log 2>&1; then
        echo ok
        host_binaries=build/scenario-host
    else
        echo FAILED
        tail -20 build/scenarios-host.log
        host_failure="drakkar-host did not build, see build/scenarios-host.log"
    fi
    break
done

printf 'Building %s… ' "$app"
if APP_PATH=$app APP_NAME="Drakkar Scenarios" BUNDLE_ID=dev.drakkar.scenarios DRAKKAR_BUILD=$host_build \
    DRAKKAR_HOST_BINARIES=$host_binaries DRAKKAR_HOST_ARCHS=$host_archs \
    Scripts/package_app.sh debug >build/scenarios-build.log 2>&1; then
    echo ok
    release_heavy
else
    echo FAILED
    tail -20 build/scenarios-build.log
    exit 2
fi

# Short: the data folder's Unix socket path must stay within 103 bytes.
tmp=${TMPDIR:-/tmp}
root=$(mktemp -d "${tmp%/}/ds-XXXXXXXX") || exit 2
touch "$root/.drakkar-harness"
# The private ssh folder the app makes for this root's data folder ($TMPDIR/dks-<hash>): a launch that quits
# removes it when empty, one that is stopped leaves it. Only this run's own, as the app names it.
ssh_folder=$(DRAKKAR_HARNESS=scenario DRAKKAR_SCENARIO=--ssh-folder DRAKKAR_SCENARIO_ROOT="$root" "$binary") ||
    ssh_folder=""
case ${ssh_folder##*/} in
dks-[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) ;;
*) ssh_folder="" ;;
esac
pid=""
# The background films of take_shots, each a subshell around window_recording.
recorders=""
# The server's stage of scenario.Dockerfile a scenario needs.
server_stage() {
    case " $(needs "$1") " in *" agents "*) echo agents ;; *) echo server ;; esac
}

# The folder of the running scenario's server (Scripts/scenario_server.sh), while it has one.
server=""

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

# Ends the films still going: a recording left behind would go on filming a window number that is no longer the run's.
# A pid is ended only while it is still this script's subshell.
stop_recordings() {
    for recorder in $recorders; do
        [ "$(ps -o ppid= -p "$recorder" 2>/dev/null | tr -d ' ')" = "$$" ] || continue
        pkill -TERM -P "$recorder" 2>/dev/null
        kill "$recorder" 2>/dev/null
    done
    recorders=""
}

# Ends the background programs (schedule:run) the app started apart from itself, and their children: a launch that
# crashed or was stopped could not end its own, which would go on over the removed root. Only this checkout's
# binary, and one scenario run goes on this Mac at a time.
end_background_programs() {
    for program in $(pgrep -fx "$binary schedule:run"); do
        pkill -KILL -P "$program" 2>/dev/null
        kill -9 "$program" 2>/dev/null
    done
}

# Removes the running scenario's server, its container and folder.
stop_server() {
    [ -n "$server" ] || return 0
    Scripts/scenario_server.sh stop "$server" >>"$out/server.log" 2>&1
    server=""
}

# Ctrl-C, kill or any exit: no app left with its windows up, no server left running, no root or
# private ssh folder left behind. Only a root that carries the harness marker is removed.
clean_up() {
    stop_recordings
    stop_app
    end_children
    end_background_programs
    stop_server
    if [ -n "$ssh_folder" ] && [ -d "$ssh_folder" ]; then rm -rf "$ssh_folder"; fi
    if [ -e "$root/.drakkar-harness" ]; then rm -rf "$root"; fi
    release_lock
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
            if [ "$can_capture" != yes ]; then
                echo "could not create image from window: no Screen Recording, skipped" >"$stem.error"
            elif screencapture -l "$window" -o -x -t png "$stem.partial.png" 2>"$stem.error"; then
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
    # Films: <n>-<name>.record holds the window number, the seconds and the numbers of windows shown over it, if
    # any; Scripts/window_recording.swift films only those, in the background while the scenario goes on, into
    # <n>-<name>.mp4, makes <n>-<name>.recording once its first frames come and ends early when the scenario makes
    # <n>-<name>.stop.
    for request in "$root"/shots/*.record; do
        [ -e "$request" ] || continue
        stem=${request%.record}
        read -r window seconds also <"$request"
        rm -f "$request"
        case $also in *[!0-9,]*) also= ;; esac
        if [ "$can_capture" != yes ]; then
            echo "no Screen Recording, not filmed" >"$stem.failed"
            continue
        fi
        case "$window:$seconds" in
        *[!0-9.:]* | :* | *:)
            echo "Recording request $request is not a window number and seconds" >"$stem.error"
            mv "$stem.error" "$stem.failed"
            continue
            ;;
        esac
        (
            recorded=0
            "$recording_tool" "$window" "$seconds" "$stem.partial.mp4" "$stem.recording" "$stem.stop" "$also" "$stem.shown" 2>"$stem.error" && recorded=1
            rm -f "$stem.stop" "$stem.shown"
            if [ "$recorded" = 1 ] && mv "$stem.partial.mp4" "$stem.mp4" 2>>"$stem.error"; then
                rm -f "$stem.error"
                exit 0
            fi
            [ -s "$stem.error" ] || echo "window_recording failed without a message" >"$stem.error"
            cat "$stem.error" >>"$1"
            mv "$stem.error" "$stem.failed"
        ) &
        recorders="$recorders $!"
    done
}

failed=0
passed=""
summary=""
# One "name<TAB>ok|fail<TAB>reason" a scenario, for the summary by block.
outcomes=""
tab=$(printf '\t')
for name in "$@"; do
    out=$results/$name
    rm -rf "$out"
    mkdir -p "$out"
    started=$(date +%s)
    status=1
    outcome=""
    ssh_config=""
    limit=$(time_limit "$name")
    if case " $(needs "$name") " in *" server "*) true ;; *) false ;; esac; then
        # A server of its own, up before the first launch and gone after the last.
        server=$(mktemp -d "${tmp%/}/dss-XXXXXXXX") || exit 2
        if [ -n "$host_failure" ]; then
            outcome="SCENARIO $name FAIL step=server: $host_failure"
        elif Scripts/scenario_server.sh start "$server" $$ "$(server_stage "$name")" >"$out/server.log" 2>&1; then
            ssh_config=$server/ssh_config
        else
            outcome="SCENARIO $name FAIL step=server: its server did not start, see $out/server.log"
        fi
        [ -z "$outcome" ] || echo "$outcome" >>"$out/stdout.log"
    fi
    launch=0
    again=$([ -z "$outcome" ] && echo 1)
    while [ "$again" = 1 ]; do
        again=0
        launch=$((launch + 1))
        launch_started=$(date +%s)
        # The launch's own outcome comes after the lines of the launches before.
        lines_before=$(wc -l 2>/dev/null <"$out/stdout.log" || echo 0)
        # From /, not a repository: a first launch opens the repository it starts in.
        (cd / && exec env \
            DRAKKAR_HARNESS=scenario \
            DRAKKAR_SCENARIO="$name" \
            DRAKKAR_SCENARIO_ROOT="$root" \
            DRAKKAR_SCENARIO_LAUNCH="$launch" \
            DRAKKAR_SCENARIO_SHOTS="$shots" \
            DRAKKAR_FAKE_CLAUDE="$fake_claude" \
            DRAKKAR_FAKE_CODEX="${fake_claude%/*}/fake-codex.sh" \
            DRAKKAR_SSH_CONFIG="$ssh_config" \
            GIT_CONFIG_GLOBAL=/dev/null \
            GIT_CONFIG_NOSYSTEM=1 \
            "$binary" ${locale:+-AppleLocale "$locale"}) >>"$out/stdout.log" 2>>"$out/stderr.log" &
        pid=$!
        while kill -0 "$pid" 2>/dev/null; do
            [ "$shots" = 1 ] && take_shots "$out/stderr.log"
            if [ $(($(date +%s) - launch_started)) -ge "$limit" ]; then
                echo "SCENARIO $name FAIL step=launch $launch: stopped after $limit s" >>"$out/stdout.log"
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
        outcome=$(tail -n +"$((lines_before + 1))" "$out/stdout.log" | grep '^SCENARIO ' | tail -1)
        if [ "$status" -eq 0 ] && [ "$outcome" = "SCENARIO $name RELAUNCH" ]; then
            # The next launch writes report.json anew.
            cp "$root/report.json" "$out/report-launch-$launch.json" 2>/dev/null
            again=1
        fi
    done
    stop_server
    seconds=$(($(date +%s) - started))
    # Without a launch the root still holds the scenario before.
    if [ "$launch" -gt 0 ]; then
        cp "$root/report.json" "$out/" 2>/dev/null
        for picture in "$root"/shots/*.png "$root"/shots/*.mp4 "$root"/shots/*.timeline.json; do
            [ -e "$picture" ] && cp "$picture" "$out/"
        done
    fi
    if [ "$status" -eq 0 ] && [ "$outcome" = "SCENARIO $name PASS" ]; then
        line="PASS  $name (${seconds} s)"
        passed="$passed $(passed_part "$name")"
        outcomes="$outcomes$name${tab}ok$tab
"
    else
        failed=$((failed + 1))
        line="FAIL  $name (${seconds} s, exit $status): ${outcome:-no outcome line, see $out/stderr.log}"
        reason=${outcome#"SCENARIO $name FAIL "}
        outcomes="$outcomes$name${tab}fail$tab${reason:-exit $status, see $out/stderr.log}
"
    fi
    echo "$line"
    summary="$summary$line
"
done

total=$#
echo
printf '%s' "$summary"
echo "$((total - failed)) of $total passed; reports and screenshots in $results/"
echo
# By block, in the order the blocks first ran: "review ✓ 3/3", "git ✗ 1/2 merge-tool: <reason>".
# The listing goes through the environment: awk -v takes no newlines.
printf '%s' "$outcomes" | ROWS=$rows awk -F '\t' '
    BEGIN {
        n = split(ENVIRON["ROWS"], lines, "\n")
        for (i = 1; i <= n; i++) { split(lines[i], cell, "\t"); block[cell[1]] = cell[2] }
    }
    {
        b = block[$1]
        if (!(b in total)) order[++blocks] = b
        total[b]++
        if ($2 == "ok") passed[b]++
        else failures[b] = failures[b] (failures[b] == "" ? " " : "; ") $1 ": " $3
    }
    END {
        for (i = 1; i <= blocks; i++) {
            b = order[i]
            mark = (passed[b] == total[b]) ? "✓" : "✗"
            printf "%s %s %d/%d%s\n", b, mark, passed[b], total[b], failures[b]
        }
    }'
if [ "$shots" = 0 ] && [ -n "$passed" ]; then
    # shellcheck disable=SC2086 # one part per word
    passed_remember "$invocation" $passed
fi
if [ "$failed" -eq 0 ]; then exit 0; else exit 1; fi
