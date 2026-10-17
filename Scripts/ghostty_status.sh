#!/bin/bash
# Shows how far the pinned Ghostty commit is behind upstream main and what an
# update would touch: the include/ghostty.h diff (our API), upstream commits on
# the embedding paths and on the files our patches change, whether each patch
# still applies to main, and the ghostty.h symbols DrakkarTerminal uses that
# changed or disappeared. Read-only: it fetches into the Ghostty clone that
# build_ghosttykit.sh caches but never checks out there (a build may be using
# that working tree), and it builds nothing. Always exits 0.
set -euo pipefail
cd "$(dirname "$0")/.."

CACHE=${DRAKKAR_CACHE:-$HOME/.cache/drakkar}
SRC=$CACHE/ghostty
HEADER=include/ghostty.h
API_PATHS=("$HEADER" src/apprt/embedded.zig src/renderer/Metal.zig)
DIFF_LINES=${DIFF_LINES:-200}

trap 'echo "ghostty_status: stopped at line $LINENO"; exit 0' ERR

PIN=$(sed -n 's/^GHOSTTY_COMMIT=//p' Scripts/build_ghosttykit.sh)
ZIG_PIN=$(sed -n 's/^ZIG_VERSION=//p' Scripts/build_ghosttykit.sh)
PATCHES=(Patches/ghostty/*.patch)
[ -e "${PATCHES[0]}" ] || PATCHES=()

g() { git -C "$SRC" "$@"; }
info() { g log -1 --format='%h %cs %s' "$1"; }

if [ ! -d "$SRC/.git" ]; then
  git clone --quiet --filter=blob:none --no-checkout https://github.com/ghostty-org/ghostty.git "$SRC"
fi
if ! g fetch --quiet origin main; then
  echo "ghostty_status: cannot fetch origin/main (offline?)"
  exit 0
fi
g cat-file -e "$PIN^{commit}" 2>/dev/null || g fetch --quiet origin "$PIN"
MAIN=$(g rev-parse origin/main)

echo "pin:    $(info "$PIN")"
echo "main:   $(info "$MAIN")"
echo "behind: $(g rev-list --count "$PIN..$MAIN") commits"
zig_main=$(g show "$MAIN:build.zig.zon" | sed -n 's/.*minimum_zig_version = "\(.*\)".*/\1/p')
echo "zig:    pinned $ZIG_PIN, main needs ${zig_main:-?}$([ "$zig_main" = "$ZIG_PIN" ] || echo '  <- bump ZIG_VERSION and ZIG_SHA256 (ziglang.org/download/index.json)')"

echo
echo "== $HEADER pin..main"
stat=$(g diff --stat "$PIN" "$MAIN" -- "$HEADER")
if [ -z "$stat" ]; then
  echo "unchanged"
else
  echo "$stat" | tail -1
  g diff -U2 "$PIN" "$MAIN" -- "$HEADER" | sed 1,4d >"${TMPDIR:-/tmp}/ghostty_h.diff.$$"
  head -n "$DIFF_LINES" "${TMPDIR:-/tmp}/ghostty_h.diff.$$"
  total=$(wc -l <"${TMPDIR:-/tmp}/ghostty_h.diff.$$")
  [ "$total" -le "$DIFF_LINES" ] || echo "… $((total - DIFF_LINES)) more lines (DIFF_LINES=$total to see all)"
  rm -f "${TMPDIR:-/tmp}/ghostty_h.diff.$$"
fi

list_commits() {
  local title=$1
  shift
  local count
  count=$(g rev-list --count --no-merges "$PIN..$MAIN" -- "$@")
  echo
  echo "== $title: $count commits"
  [ "$count" -eq 0 ] || g log -n 12 --no-merges --format='%h %cs %s' "$PIN..$MAIN" -- "$@"
  [ "$count" -le 12 ] || echo "… $((count - 12)) more"
}
list_commits "embedding (${API_PATHS[*]})" "${API_PATHS[@]}"

patched=()
for patch in "${PATCHES[@]}"; do
  while read -r file; do patched+=("$file"); done < <(sed -n 's|^+++ b/||p' "$patch")
done
if [ ${#patched[@]} -gt 0 ]; then
  read -r -a patched <<<"$(printf '%s\n' "${patched[@]}" | sort -u | tr '\n' ' ')"
  list_commits "patched files (${patched[*]})" "${patched[@]}"
fi

# A throwaway index instead of a worktree: nothing is checked out, only the
# blobs the patches touch are fetched.
echo
echo "== patches on main"
index=$(mktemp "${TMPDIR:-/tmp}/ghostty_index.XXXXXX")
GIT_INDEX_FILE=$index g read-tree "$MAIN"
for patch in "${PATCHES[@]}"; do
  if err=$(GIT_INDEX_FILE=$index g apply --cached --check "$PWD/$patch" 2>&1); then
    echo "ok      $(basename "$patch")"
  else
    echo "FAILS   $(basename "$patch"): $(echo "$err" | head -1)"
  fi
done
rm -f "$index"

echo
echo "== DrakkarTerminal symbols"
ids() { grep -oE '\b(ghostty|GHOSTTY)_[A-Za-z0-9_]+' | sort -u || true; }
pin_ids=$(g show "$PIN:$HEADER" | ids)
main_ids=$(g show "$MAIN:$HEADER" | ids)
# Only names the pinned header declares: the sources also mention env vars
# like GHOSTTY_RESOURCES_DIR.
used=$(grep -rhoE '\b(ghostty|GHOSTTY)_[A-Za-z0-9_]+' Sources/DrakkarTerminal | sort -u | comm -12 - <(echo "$pin_ids"))
removed_ids=$(g diff -U0 "$PIN" "$MAIN" -- "$HEADER" | grep -E '^-[^-]' | ids) || true
gone=$(comm -23 <(echo "$used") <(echo "$main_ids"))
touched=$(comm -12 <(echo "$used") <(echo "$removed_ids") | comm -23 - <(echo "$gone"))
added=$(comm -13 <(echo "$pin_ids") <(echo "$main_ids"))
oneline() { if [ -n "$1" ]; then echo "$1" | tr '\n' ' '; echo; else echo none; fi; }
echo "used:              $(echo "$used" | wc -l | tr -d ' ')"
echo "gone on main:      $(oneline "$gone")"
echo "on removed lines:  $(oneline "$touched")"
echo "new on main:       $(oneline "$added")"
echo "(a field changed inside a used struct shows only in the diff above)"
exit 0
