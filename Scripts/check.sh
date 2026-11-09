#!/bin/sh
# Runs every mechanical check in the order the review skill expects:
# build, lint, format, tests. Stops at the first failure.
#
# Prints one line per step, the errors of a failed step and the test summary;
# the whole output goes to .build/check.log (and to the console on CI).
#
# Usage: Scripts/check.sh                    every test
#        Scripts/check.sh DrakkarStateTests  build, lint and format as always, tests of the named
#                                            test targets only (the ones the change touches)
set -u
cd "$(dirname "$0")/.." || exit 1

# Run from a Drakkar tab, the tests would inherit its hook address and agent copies folder
# and reach the running app and ~/.drakkar.
for name in $(env | sed -n 's/^\(DRAKKAR_[A-Za-z0-9_]*\)=.*/\1/p'); do unset "$name"; done

for target in "$@"; do
    [ -d "Tests/$target" ] || { echo "No test target $target; there are: $(ls Tests | tr '\n' ' ')" >&2; exit 1; }
done

log=.build/check.log
mkdir -p .build
: >"$log"

step() {
    name=$1
    shift
    printf '%s… ' "$name"
    if "$@" >>"$log" 2>&1; then
        echo ok
        return
    fi
    echo FAILED
    if [ -n "${CI:-}" ]; then
        cat "$log"
    else
        errors=$(grep -E 'error:|✘' "$log" | sort -u | head -40)
        if [ -n "$errors" ]; then echo "$errors"; else tail -20 "$log"; fi
        echo "Full log: $log"
    fi
    exit 1
}

step ghosttykit Scripts/build_ghosttykit.sh
step build swift build --explicit-target-dependency-import-check error
step lint swiftlint lint --strict --quiet
step format swift format lint --strict --recursive Package.swift Sources Tests Scripts
# The suites that wait for a WKWebView's page run on their own, one test at a time, after the others: amid
# thousands of tests at once WebKit does not start the process's first page for minutes, and they give up.
webkit='^DrakkarUITests\.(MarkdownPreviewControlsTests|FlowCodeEditorPreviewTests|FlowCodeEditorLinkTests|FlowCodeEditorPageTests)'
if [ $# -eq 0 ]; then
    step test swift test --explicit-target-dependency-import-check error --skip "$webkit"
    step webkit swift test --explicit-target-dependency-import-check error --no-parallel --filter "$webkit"
else
    filter="^($(echo "$@" | tr ' ' '|'))\\."
    step test swift test --explicit-target-dependency-import-check error --filter "$filter" --skip "$webkit"
    case " $* " in
    *" DrakkarUITests "*)
        step webkit swift test --explicit-target-dependency-import-check error --no-parallel --filter "$webkit"
        ;;
    esac
fi
grep -E 'Test run with [0-9]+ tests' "$log" | tail -2
