#!/bin/sh
# Runs every mechanical check in the order the review skill expects:
# build, tokens, imports, stored properties, type lengths, engine areas, data files, lint, lengths, format, tests.
# Stops at the first failure.
#
# Prints one line per step, the errors of a failed step and the test summary;
# the whole output goes to .build/check.log.
#
# Usage: Scripts/check.sh                    every test
#        Scripts/check.sh DrakkarStateTests  build, lint and format as always, tests of the named
#                                            test targets only (the ones the change touches)
#        Scripts/check.sh --lint | --build | --tests [targets]
#                                            one part alone, as CI's jobs run them
#        Scripts/check.sh --quick [base]     build, lint (format of the changed files alone), every unit test, and
#                                            of the integration tests those the change since base (develop) touches
#                                            (Scripts/quick_tests.sh); neither Linux machines nor timed bounds
#        Scripts/check.sh --force …          runs even what already passed on these files (DRAKKAR_FORCE=1 too)
#
# A run whose parts (lint, build, each test target) all passed on exactly these files is skipped
# (Scripts/passed_runs.sh); one that runs waits its turn in the Mac's queue of heavy runs (Scripts/machine_lock.sh).
set -u
cd "$(dirname "$0")/.." || exit 1
command="Scripts/check.sh $*"

passed_force=${DRAKKAR_FORCE:-0}
part=
quick=0
while [ $# -gt 0 ]; do
    case $1 in
        --force) passed_force=1 ;;
        --lint | --build | --tests) part=${1#--} ;;
        --quick) quick=1 ;;
        *) break ;;
    esac
    shift
done
left_out=
if [ "$quick" = 1 ]; then
    [ -z "$part" ] && [ $# -le 1 ] || { echo "--quick takes a base commit alone" >&2; exit 1; }
    quick_base=${1:-develop}
    left_out=$(Scripts/quick_tests.sh "$quick_base") || exit 1
    set --
fi
runs() { [ -z "$part" ] || [ "$part" = "$1" ]; }

# Run from a Drakkar tab, the tests would inherit its hook address and agent copies folder and reach the running app
# and ~/.drakkar; Claude Code's own variables (CLAUDE_CONFIG_DIR, ANTHROPIC_API_KEY, those of a session this runs in)
# would point a claude a test starts at the user's config and account.
for name in $(env | sed -En 's/^((DRAKKAR|CLAUDE|ANTHROPIC)_[A-Za-z0-9_]*|CLAUDECODE)=.*/\1/p'); do unset "$name"; done

for target in "$@"; do
    [ -d "Tests/$target" ] || { echo "No test target $target; there are: $(ls Tests | tr '\n' ' ')" >&2; exit 1; }
done

# The pinned SwiftLint: another version passes or fails other code than everyone else's.
# shellcheck source=Scripts/pins.env
. Scripts/pins.env
swiftlint=$(swiftlint version 2>/dev/null)
if runs lint && [ "$swiftlint" != "$SWIFTLINT_VERSION" ]; then
    echo "SwiftLint here is ${swiftlint:-missing}, the pinned one is $SWIFTLINT_VERSION (Scripts/pins.env)." >&2
    echo "Install that one: brew upgrade swiftlint, or portable_swiftlint.zip of github.com/realm/SwiftLint/releases." >&2
    exit 1
fi

# shellcheck source=Scripts/passed_runs.sh
. Scripts/passed_runs.sh
parts=""
if runs lint; then parts="lint"; fi
if runs build; then parts="$parts build"; fi
if [ "$quick" = 1 ]; then
    parts="$parts tests-quick:$(printf '%s' "$left_out" | shasum | cut -c1-12)"
elif runs tests; then
    for target in "$@"; do parts="$parts tests:$target"; done
    if [ $# -eq 0 ]; then
        for target in Tests/*/; do
            target=${target%/}
            parts="$parts tests:${target#Tests/}"
        done
    fi
fi
passed_basis
# Word splitting is wanted: one part a word.
# shellcheck disable=SC2086
if passed_all Scripts/check.sh $parts; then exit 0; fi
# shellcheck source=Scripts/machine_lock.sh
. Scripts/machine_lock.sh
queue_heavy "$command"

log=.build/check.log
mkdir -p .build
: >"$log"

step() {
    name=$1
    shift
    printf '%s… ' "$name"
    started=$(date +%s)
    if "$@" >>"$log" 2>&1; then
        echo "ok ($(($(date +%s) - started)) s)"
        return
    fi
    echo "FAILED ($(($(date +%s) - started)) s)"
    # Swift Testing's failures with the lines that give their reason, in the log's order; its progress lines are
    # skipped, as a test's name may hold "error:" and would crowd the failures out.
    errors=$(awk '/^✘/ { print; detail = /recorded an issue/; next }
        detail && /^↳/ { print; next }
        { detail = 0 }
        /^(◇|✔|↳)/ { next }
        /error:/ { print }' "$log" | awk '!seen[$0]++' | head -60)
    if [ -n "$errors" ]; then echo "$errors"; else tail -20 "$log"; fi
    echo "Full log: $log"
    exit 1
}

# The Swift theme and the kit's tokens.css are generated from Design/tokens.json: a token changed without
# gen_theme.swift leaves the app and the mockups on different values. The generator also rewrites the design
# system's rgba copy of a colour taken at an alpha (`of`, `alpha`) whose base changed. Regenerates them and fails if
# any changed.
tokens_fresh() {
    generated="Sources/DrakkarCore/Design/DesignTokens+Generated.swift Design/tokens.css Design/tokens.json"
    before=$(cat $generated | shasum)
    swift Scripts/gen_theme.swift || return 1
    [ "$(cat $generated | shasum)" = "$before" ] && return
    echo "✘ Design/tokens.json changed without swift Scripts/gen_theme.swift: regenerated $generated, commit them."
    return 1
}

# The kit is what drafts copy: a radius or font size typed in its CSS drifts from the app when the token changes.
kit_tokens() {
    found=$(awk '/<style id="kit">/,/<\/style>/' Design/kit.html | sed -E 's/calc\((var\([^)]*\)|[^()])*\)//g' |
        grep -nE 'border-radius:[^;}]*[0-9](px|%)|font-size: *[0-9]|font: *[0-9]+ +[0-9.]+px')
    [ -z "$found" ] && return
    echo "✘ Design/kit.html: radii and font sizes in <style id=\"kit\"> come from tokens.css (var(--radius-*), var(--text-*-size))"
    echo "$found"
    return 1
}

format_changed() {
    {
        git diff --name-only --diff-filter=d "$quick_base...HEAD"
        git diff --name-only --diff-filter=d HEAD
        git ls-files --others --exclude-standard
    } | grep '\.swift$' | sort -u | while IFS= read -r file; do
        [ ! -f "$file" ] || swift format lint --strict "$file" || exit 1
    done
}

# For lint too: check_imports.swift has SwiftPM describe the package, which fails without the xcframework.
step ghosttykit Scripts/build_ghosttykit.sh
if runs build; then step build swift build --explicit-target-dependency-import-check error; fi
if runs lint; then
    step tokens tokens_fresh
    step imports swift Scripts/check_imports.swift
    step properties swift Scripts/check_properties.swift
    step type-lengths swift Scripts/check_type_lengths.swift
    step engine-areas swift Scripts/check_engine_areas.swift
    step data-files swift Scripts/check_data_files.swift
    step kit kit_tokens
    step lint swiftlint lint --strict --quiet
    step lengths swiftlint lint --strict --quiet --config .swiftlint-length.yml
    if [ "$quick" = 1 ]; then
        step format format_changed
    else
        step format swift format lint --strict --recursive Package.swift Sources Tests Scripts
    fi
fi
# A pass with the timed bounds skipped under load is not remembered: the next run checks them.
bounds_skipped=0
remember() {
    # shellcheck disable=SC2086
    [ "$bounds_skipped" = 1 ] || passed_remember "$command" $parts
}
runs tests || {
    remember
    exit 0
}
# Swift Testing starts every test of the run at once unless told a width: thousands of tests, their programs and
# their `docker exec`s at once kept the load of an 8-core Mac near 180, and tests that only waited their turn ran out
# their hang guards. Two tests a core keep the load near the cores and end the run sooner than more would: the
# programs, shells and Linux daemons of more tests at once only slow each other down.
cores=$(sysctl -n hw.ncpu 2>/dev/null || nproc)
SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=${SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH:-$((cores * 2))}
export SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH

# Suites that run on their own, one test at a time, after the others. Those that wait for a WKWebView's page: amid
# many tests at once WebKit does not start the process's first page for minutes, and they give up. Those that measure
# how fast something happens by the clock, which any other work on the Mac slows: they check their bounds only with
# DRAKKAR_TIMED_TESTS=1, which the timed step sets.
webkit='^DrakkarUITests\.(MarkdownPreviewControlsTests|FlowCodeEditorPreviewTests|FlowCodeEditorLinkTests|FlowCodeEditorPageTests|AskConversationViewTests)'
timed='^DrakkarHostTests\.HostSuites/ShapedLinkTests'
apart="($webkit|$timed)"
run_tests() {
    swift test --explicit-target-dependency-import-check error "$@"
}
# The Mac stays busy for a while after the tests before (their programs, Docker's Linux machines), and an echo the
# timed suites measure meanwhile takes twice its time: they start once the one-minute load is below the cores, three
# minutes at most. A load that no longer falls is other work on the Mac, which waiting does not end: they start then
# without their bounds, which no clock holds under it; the simulations of the flow control check the same on their
# own clock.
settled() {
    waited=0
    before=$(one_minute_load)
    while [ "$waited" -lt 180 ] && busy; do
        sleep 15
        waited=$((waited + 15))
        now=$(one_minute_load)
        if awk -v now="$now" -v before="$before" 'BEGIN { exit !(now > before * 0.9) }'; then break; fi
        before=$now
    done
    if busy; then
        echo "timed… load $(one_minute_load) on $cores cores, bounds skipped"
        unset DRAKKAR_TIMED_TESTS
        bounds_skipped=1
    fi
    "$@"
}
busy() {
    awk -v load="$(one_minute_load)" -v cores="$cores" 'BEGIN { exit !(load >= cores) }'
}
# On macOS the timed suites run on Docker's Linux machines: without Docker only the wait for the load would be left.
timed_step() {
    if [ "$(uname -s)" = Darwin ] && ! command -v docker >/dev/null; then
        echo "timed… skipped (no Docker for the Linux machines)"
        return
    fi
    DRAKKAR_TIMED_TESTS=1
    export DRAKKAR_TIMED_TESTS
    step timed settled run_tests --no-parallel --filter "$timed"
    unset DRAKKAR_TIMED_TESTS
}
one_minute_load() {
    if [ -r /proc/loadavg ]; then cut -d' ' -f1 /proc/loadavg; else sysctl -n vm.loadavg | awk '{ print $2 }'; fi
}
if [ "$quick" = 1 ]; then
    DRAKKAR_NO_LINUX_MACHINES=1
    export DRAKKAR_NO_LINUX_MACHINES
    step test run_tests --skip "$apart${left_out:+|$left_out}"
    step webkit run_tests --no-parallel --filter "$webkit"
elif [ $# -eq 0 ]; then
    step test run_tests --skip "$apart"
    timed_step
    step webkit run_tests --no-parallel --filter "$webkit"
else
    filter="^($(echo "$@" | tr ' ' '|'))\\."
    step test run_tests --filter "$filter" --skip "$apart"
    case " $* " in
    *" DrakkarHostTests "*) timed_step ;;
    esac
    case " $* " in
    *" DrakkarUITests "*) step webkit run_tests --no-parallel --filter "$webkit" ;;
    esac
fi
grep -E 'Test run with [0-9]+ tests' "$log" | tail -3
remember
