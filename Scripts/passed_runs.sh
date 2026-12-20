# shellcheck shell=sh
# Runs that passed, remembered by what they ran on, so the same run on the same files is not run again: agents ran a
# check green and then ran it again before the merge with nothing changed. Sourced from the repository's root; its
# variables start with pr_.
#
# A run names its parts (lint, a test target, a scenario) and is skipped when every part passed on the same content
# of the checkout with the same toolchain. Its parts are forgotten as it starts, so a run that fails or is stopped runs
# in full next time; they are remembered when it ends green on files that did not change meanwhile.
# passed_force=1 (--force, DRAKKAR_FORCE=1) runs it whatever passed.

passed_folder=${XDG_CACHE_HOME:-$HOME/.cache}/drakkar/passed-runs
passed_force=${passed_force:-0}
# Read by no check or scenario: an edit to them leaves a pass standing.
passed_unread='README\.md|README\.ru\.md|CONTRIBUTING\.md|\.github'

# The checkout as a run reads it, as git ids of its top-level entries: tracked files as they are on disk, staged or
# not, and new files git does not ignore. Only the entries given, or all that a run reads. The index is copied, so
# git hashes only the files whose times changed.
checkout_content() {
    pr_index=$(mktemp "${TMPDIR:-/tmp}/drakkar-index.XXXXXX") || return 1
    cp "$(git rev-parse --git-path index)" "$pr_index" 2>/dev/null || :
    pr_tree=$(GIT_INDEX_FILE=$pr_index git add -A >/dev/null 2>&1 && GIT_INDEX_FILE=$pr_index git write-tree)
    pr_status=$?
    rm -f "$pr_index"
    [ "$pr_status" = 0 ] || return 1
    git ls-tree "$pr_tree" -- "$@" | grep -vE "	($passed_unread)\$"
}

# Each line on its own: a script under set -e would stop the basis at a missing one and never skip.
toolchain() {
    swift --version 2>&1 || :
    xcode-select -p 2>/dev/null || :
    sw_vers -buildVersion 2>/dev/null || :
    uname -m
}

# passed_basis <top-level entry…>: what the parts' records are keyed by, for passed_skip and passed_remember.
passed_basis() {
    pr_entries="$*"
    pr_basis=$(checkout_content "$@" && toolchain) || pr_basis=""
}

record_of() {
    printf '%s\n%s\n' "$pr_basis" "$1" | shasum -a 256 | cut -c1-40 | sed "s|^|$passed_folder/|"
}

# passed_skip <part>: the part passed on this basis; prints when and where.
passed_skip() {
    [ "$passed_force" != 1 ] && [ -n "$pr_basis" ] && cat "$(record_of "$1")" 2>/dev/null
}

# passed_all <command> <part…>: every part passed, and the run is skipped (says so). Otherwise forgets them all.
passed_all() {
    pr_command=$1
    shift
    pr_seen=""
    for pr_part in "$@"; do
        pr_seen="$pr_seen$(passed_skip "$pr_part")
" || {
            passed_forget "$@"
            return 1
        }
    done
    echo "Skipped: passed on exactly these files already, $(printf '%s' "$pr_seen" | sort -u | paste -sd ';' -)."
    echo "$pr_command --force runs it again."
}

passed_forget() {
    [ -n "$pr_basis" ] || return 0
    for pr_part in "$@"; do rm -f "$(record_of "$pr_part")"; done
}

# passed_remember <command> <part…>: records the parts, unless the checkout changed while they ran.
passed_remember() {
    [ -n "$pr_basis" ] || return 0
    pr_before=$pr_basis
    # Word splitting is wanted: the entries have no spaces.
    # shellcheck disable=SC2086
    passed_basis $pr_entries
    if [ "$pr_basis" != "$pr_before" ]; then
        echo "The checkout changed during the run: its pass is not remembered."
        return 0
    fi
    pr_command=$1
    shift
    mkdir -p "$passed_folder" || return 0
    pr_line="$(date '+%Y-%m-%d %H:%M') in $(basename "$PWD") ($(git branch --show-current 2>/dev/null)): $pr_command"
    for pr_part in "$@"; do printf '%s\n' "$pr_line" >"$(record_of "$pr_part")"; done
    find "$passed_folder" -type f -mtime +30 -delete 2>/dev/null
    return 0
}
