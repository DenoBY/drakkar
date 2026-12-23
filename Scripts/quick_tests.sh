#!/bin/sh
# Prints what Scripts/check.sh --quick leaves out: a regular expression for `swift test --skip` with the files of the
# integration tests (those that start git, a shell or a host) the change since base does not touch.
#
# An integration test stays in when its file is in the changed code's area (Tests/<module>Tests/<area> for
# Sources/<module>/<area>), shares a topic with a changed file, or changed itself. A change to what they all stand on
# (their support, the process runner, Package.swift) keeps every one.
#
# Usage: Scripts/quick_tests.sh [--list] [base]      base is develop by default; --list prints the tests kept instead
set -u
cd "$(dirname "$0")/.." || exit 2
list=0
[ "${1:-}" = "--list" ] && list=1 && shift
base=${1:-develop}
git rev-parse --verify --quiet "$base^{commit}" >/dev/null || { echo "No commit $base to compare with" >&2; exit 2; }

starts_programs='DiskWorkspaces|TempRepository|DiskWorktreeManager|SystemProcessRunner|TestProcesses|HostKind|InProcessHost|LinuxMachines|ProcessTransport|WorkspaceSettingsOnDisk|DockerSSHServer|InstallServer'

changed=$({
    git diff --name-only --no-renames "$base...HEAD" && git diff --name-only --no-renames HEAD &&
        git ls-files --others --exclude-standard
} | sort -u) || exit 2
integration=$(grep -rlE "$starts_programs" Tests --include='*Tests.swift' | sort)

printf '%s\n' "$changed" "--" "$integration" | awk -v list="$list" '
    BEGIN {
        topics = split("Delet|Remov|Trash Merg|Conflict|Rebase|Squash Setup|Teardown AgentFile|Synced|CopyList " \
            "Subagent|AgentCop|LeftBehind Branch|Checkout|Upstream Push|Pull|Fetch|UpdateProject " \
            "Commit|Stash|Rollback Backlog Inbox|Automation Connection|OAuth|SignIn Flow Ask Session|Transcript " \
            "LanguageServer|LSP Port", topic, " ")
        everything = "^(Package\\.swift|Package\\.resolved|Scripts/pins\\.env|Tests/DrakkarTestSupport/" \
            "|Tests/[^/]*/Support/|Sources/[^/]*/Process/|Sources/DrakkarModel/Process/)"
    }
    $0 == "--" { tests = 1; next }
    $0 == "" { next }
    !tests {
        touched[$0] = 1
        if ($0 ~ everything) all = 1
        n = split($0, part, "/")
        if (part[1] != "Sources") next
        if (n > 3) area["Tests/" part[2] "Tests/" part[3] "/"] = 1
        name = part[n]
        for (i = 1; i <= topics; i++) if (name ~ topic[i]) wanted[i] = 1
        next
    }
    {
        n = split($0, part, "/")
        keep = all || ($0 in touched) || (n > 3 && (part[1] "/" part[2] "/" part[3] "/") in area)
        for (i in wanted) if (part[n] ~ topic[i]) keep = 1
        if (keep) { if (list) print; next }
        file = part[n]
        sub(/\.swift$/, "", file)
        left = left (left == "" ? "" : "|") part[2] "\\..*/" file
    }
    END { if (!list && left != "") print "^(" left ")\\.swift:" }'
