# shellcheck shell=sh
# Locks every checkout on this Mac shares: a folder in the user's own temporary folder, made with mkdir by the run
# that holds it, with its pid and who it is. A lock whose run is gone is taken. Sourced; its variables start with ml_.
#
# The queue of heavy runs: whole-package builds and test runs (Scripts/check.sh, Scripts/heavy.sh swift test), the
# Linux checks and drakkar-host builds in Docker, the scenarios' app build. Two of them at once on a Mac of four
# performance cores each take about three times as long, and the timed tests and hang guards of both fail.

HEAVY_RUNS=1

# The user's own temporary folder, not TMPDIR: site_shots.sh and promo.sh run with TMPDIR=/tmp, and a lock there
# would not see a normal run's.
locks_folder() {
    # Linux has no such variable: getconf fails there, which under set -e would end this with no folder printed.
    ml_folder=$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null) || ml_folder=""
    ml_folder=${ml_folder:-/tmp}
    printf '%s' "${ml_folder%/}"
}

# The run as other runs name it while they wait for it: checkout, branch, pid and command.
run_owner() {
    printf '%s (%s), pid %s: %s' "$(basename "$PWD")" "$(git branch --show-current 2>/dev/null)" "$$" "$1"
}

lock_owner() {
    cat "$1/owner" 2>/dev/null || printf 'pid %s' "$(cat "$1/pid" 2>/dev/null)"
}

# Takes the lock folder <lock> for the run <owner>, if it is free or its run is gone.
take_lock() {
    if mkdir "$1" 2>/dev/null; then
        run_owner "$2" >"$1/owner"
        echo $$ >"$1/pid"
        return 0
    fi
    ml_holder=$(cat "$1/pid" 2>/dev/null)
    if [ -n "$ml_holder" ]; then
        kill -0 "$ml_holder" 2>/dev/null && return 1
    elif [ -z "$(find "$1" -maxdepth 0 -mtime +5s 2>/dev/null)" ]; then
        # Made seconds ago: its run is between mkdir and the pid. Older, it lost its run there.
        return 1
    fi
    # Moved aside before it is removed: a waiter that found the same dead run and already took the lock anew keeps it.
    ml_grave="$1.gone.$$"
    mv "$1" "$ml_grave" 2>/dev/null || return 1
    if [ "$(cat "$ml_grave/pid" 2>/dev/null)" != "$ml_holder" ]; then
        mv "$ml_grave" "$1" 2>/dev/null
        return 1
    fi
    rm -rf "$ml_grave"
    mkdir "$1" 2>/dev/null || return 1
    run_owner "$2" >"$1/owner"
    echo $$ >"$1/pid"
}

release_lock_folder() {
    [ -n "$1" ] && [ "$(cat "$1/pid" 2>/dev/null)" = "$$" ] && rm -rf "$1"
    return 0
}

# wait_for_lock <what is waited for> <owner> <lock…>: takes the first free lock, waiting while live runs hold them all,
# and sets taken_lock; ends the script where no lock can be made. Says whom it waits for, again when they change, and
# how long it waited.
wait_for_lock() {
    ml_what=$1
    ml_owner=$2
    shift 2
    ml_told=""
    ml_since=$(date +%s)
    for ml_lock in "$@"; do
        # mkdir fails there forever, which looks like a lock another run holds.
        [ -w "${ml_lock%/*}/" ] || {
            echo "Cannot make the lock $ml_lock: its folder is not writable." >&2
            exit 1
        }
    done
    while :; do
        for ml_lock in "$@"; do
            if take_lock "$ml_lock" "$ml_owner"; then
                taken_lock=$ml_lock
                [ -z "$ml_told" ] || echo "Waited $(($(date +%s) - ml_since)) s for $ml_what." >&2
                return 0
            fi
        done
        ml_holders=$(for ml_lock in "$@"; do lock_owner "$ml_lock"; echo; done)
        if [ "$ml_holders" != "$ml_told" ]; then
            printf 'Waiting for %s: %s…\n' "$ml_what" "$(printf '%s' "$ml_holders" | paste -sd ';' -)" >&2
            ml_told=$ml_holders
        fi
        sleep 2
    done
}

# The pids and commands of this process's ancestors, one "pid command" a line.
ancestors() {
    ml_pid=$PPID
    while [ "${ml_pid:-1}" -gt 1 ]; do
        ml_line=$(ps -o ppid=,comm= -p "$ml_pid" 2>/dev/null | sed -E 's/^ +//; s/^([0-9]+) +/\1 /') || return 0
        [ -n "$ml_line" ] || return 0
        printf '%s %s\n' "$ml_pid" "${ml_line#* }"
        ml_pid=${ml_line%% *}
    done
}

heavy_locks() {
    ml_place=1
    while [ "$ml_place" -le "$HEAVY_RUNS" ]; do
        printf '%s/drakkar-heavy-%s.lock\n' "$(locks_folder)" "$ml_place"
        ml_place=$((ml_place + 1))
    done
}

# A run started by one that already holds a place in the queue, as a test run's drakkar-host build is.
heavy_held_above() {
    ml_holders=$(heavy_locks | while IFS= read -r ml_lock; do cat "$ml_lock/pid" 2>/dev/null || :; done)
    [ -n "$ml_holders" ] && ancestors | awk '{ print $1 }' | grep -qxF "$ml_holders"
}

# A test's own build (LinuxMachines, InstallServer) does not queue: a test run waiting for another checkout's would
# run past its hang guards.
inside_tests() {
    ancestors | grep -qE '(swiftpm-testing-helper|xctest)$'
}

# queue_heavy <command>: waits for a place in the queue of heavy runs and holds it until the script exits.
queue_heavy() {
    heavy_lock=""
    if heavy_held_above || inside_tests; then return 0; fi
    # Word splitting is wanted: the locks' paths have no spaces.
    # shellcheck disable=SC2046
    wait_for_lock "the queue of heavy runs" "$1" $(heavy_locks)
    heavy_lock=$taken_lock
    trap release_heavy EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
}

release_heavy() {
    release_lock_folder "${heavy_lock:-}"
    heavy_lock=""
}
