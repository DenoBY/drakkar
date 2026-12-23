#!/bin/sh
# The check before a merge into develop: Scripts/check.sh --quick, then Scripts/scenarios.sh --quick. It is meant to take
# five minutes; a longer one ends with where the time went. Everything else runs before a release.
#
# Usage: Scripts/quick.sh [base]      base is develop by default
set -u
cd "$(dirname "$0")/.." || exit 2
base=${1:-develop}
limit=300
keep_screen_unlocked_for_scenarios() {
    caffeinate -d -i -w $$ &
}
keep_screen_unlocked_for_scenarios
began=$(date +%s)
Scripts/check.sh --quick "$base" || exit 1
checked=$(date +%s)
Scripts/scenarios.sh --quick "$base" || exit 1
ended=$(date +%s)
echo "Quick check passed in $((ended - began)) s: tests $((checked - began)) s, scenarios $((ended - checked)) s"
if [ $((ended - began)) -gt "$limit" ]; then
    echo "Over $limit s. The slowest tests:"
    sed 's/\x1b\[[0-9;]*m//g' .build/check.log 2>/dev/null | grep -E '^✔ Suite .* passed after' |
        sed -E 's/^✔ Suite (.*) passed after ([0-9.]+) seconds.*/\2 s  \1/' | sort -rn | head -5
fi
