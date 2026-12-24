#!/bin/sh
# Runs `swift build` or `swift test` and prints only what went wrong and the totals; the whole output goes
# to .build/logs/. A failed compile alone prints a command line of tens of thousands of characters.
#
# Usage: Scripts/swift.sh build [arguments]
#        Scripts/swift.sh test --filter Module.Type [arguments]
#
# Exits as swift does, and with 1 when a filter matched no test.
set -u

most_lines=40
most_columns=300

case ${1:-} in
build | test) ;;
*)
    sed -n '5,6s/^# //p' "$0" >&2
    exit 2
    ;;
esac

cd "$(dirname "$0")/.." || exit 2
mkdir -p .build/logs
log=.build/logs/swift-$1-$$.log
find .build/logs -name 'swift-*.log' -mtime +2 -delete

swift "$@" >"$log" 2>&1
code=$?

shown=$(grep -E '(^|: )(fatal )?(error|warning): |^✘|^↳' "$log" | grep -vE '^✘ Test run with|^↳ (Testing Library Version|Target Platform): ' | awk '!seen[$0]++')
if [ -n "$shown" ]; then
    printf '%s\n' "$shown" | head -n "$most_lines" | cut -c "1-$most_columns"
    count=$(printf '%s\n' "$shown" | wc -l | tr -d ' ')
    [ "$count" -le "$most_lines" ] || echo "… $((count - most_lines)) more lines in $log"
elif [ "$code" -ne 0 ]; then
    tail -n 20 "$log" | cut -c "1-$most_columns"
fi
grep -E '^Build complete|Test run with [0-9]+ test' "$log" | tail -n 3 | cut -c "1-$most_columns"

if [ "$1" = test ] && [ "$code" -eq 0 ] && ! grep -qE 'Test run with [1-9][0-9]* test' "$log"; then
    echo "✘ no test matched"
    code=1
fi
[ "$code" -eq 0 ] || echo "✘ swift $1 failed ($code), the whole output: $log"
exit "$code"
