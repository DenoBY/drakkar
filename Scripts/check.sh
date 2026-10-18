#!/bin/sh
# Runs every mechanical check in the order the review skill expects:
# build, lint, format, tests. Stops at the first failure.
#
# Prints one line per step, the errors of a failed step and the test summary;
# the whole output goes to .build/check.log (and to the console on CI).
set -u
cd "$(dirname "$0")/.." || exit 1

# Run from a Drakkar tab, the tests would inherit its hook address and agent copies folder
# and reach the running app and ~/.drakkar.
for name in $(env | sed -n 's/^\(DRAKKAR_[A-Za-z0-9_]*\)=.*/\1/p'); do unset "$name"; done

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
step test swift test --explicit-target-dependency-import-check error
grep -E 'Test run with [0-9]+ tests' "$log" | tail -1
