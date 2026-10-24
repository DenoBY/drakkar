import DrakkarCore
import Foundation

/// The command hooks that make Claude Code's worktrees (subagents with `isolation: "worktree"`,
/// `claude -w`, EnterWorktree) Drakkar's agent copies.
///
/// `worktree-create` replaces Claude Code's own `git worktree add`: it adds the copy under
/// `DRAKKAR_AGENT_WORKTREES` on `drakkar/<name>` from the workspace HEAD and leaves a marker with
/// `createdBy: subagent` in its gitdir, so the inventory shows it under its workspace. It then posts the
/// copy's path, and whether it reused it, to Drakkar's `POST /copy` (``LocalHookServer``) with the token on
/// a curl config, never in the argument list, and waits a little longer than `HookServerTiming.copyDeadline`:
/// Drakkar links the project's synced files of the checkout it is made from (``AgentFileLinks``), so the
/// subagent's edits of them land there, and gives a new copy the copied files, answering 202 if it is still
/// copying at its deadline. When Drakkar does not answer that it did (no Drakkar, busy, an unknown pane,
/// links that failed), the script links the agent's own files itself, as Drakkar would without settings;
/// only past curl's own deadline it does not, as Drakkar may still be at it. Without the variable for the copy's folder, or when that fails, it falls back to
/// Claude Code's place `<main>/.claude/worktrees/<name>` on `worktree-<name>`. Claude Code takes the last
/// line of stdout as the path, and a failed hook fails the whole `Agent` call, so the script prints only
/// the path and fails only when no copy could be made anywhere. `worktree-remove` (ExitWorktree only;
/// subagents never send it) removes a copy it made without `--force` and its branch with `-d`, and never
/// fails.
///
/// Both are POSIX `sh` with every value quoted, read the hook input with `/usr/bin/plutil` and run
/// only `git` and tools in `/usr/bin`. They hold no secret; they are owner-only like the shim.
package enum WorktreeHooks {
    /// Where the scripts are.
    package struct Paths: Sendable, Hashable {
        package var create: URL
        package var remove: URL
    }

    /// Folder of the scripts in the Application Support folder.
    static let folderName = "hooks"
    /// Seconds Claude Code waits for `worktree-create`: a large checkout takes a while, and a timeout
    /// fails the subagent.
    static let createTimeout = 600
    /// Seconds Claude Code waits for `worktree-remove`.
    static let removeTimeout = 120
    /// Seconds `worktree-create` waits for Drakkar to copy the copy list: a little longer than the server
    /// lets it, so the hook reads the server's 202 at its deadline instead of a dropped connection, which
    /// it would take for no Drakkar.
    static let copyTimeout = HookServerTiming().copyDeadline.components.seconds + 5

    /// The scripts inside `folder`.
    package static func paths(in folder: AppSupportFolder) -> Paths {
        let hooks = folder.url.appending(path: folderName, directoryHint: .isDirectory)
        return Paths(
            create: hooks.appending(path: "worktree-create", directoryHint: .notDirectory),
            remove: hooks.appending(path: "worktree-remove", directoryHint: .notDirectory)
        )
    }

    /// Writes both scripts into `folder`, replacing those of an earlier launch.
    ///
    /// - Returns: Their paths.
    /// - Throws: `PersistenceError.writeFailed`.
    package static func write(in folder: AppSupportFolder) throws(PersistenceError) -> Paths {
        let paths = paths(in: folder)
        try ShellIntegration.write(createScript, to: paths.create, permissions: 0o700)
        try ShellIntegration.write(removeScript, to: paths.remove, permissions: 0o700)
        return paths
    }

    /// The hook's command line: the script's path quoted for the shell Claude Code runs it with.
    static func command(_ script: URL) -> String {
        "'" + script.path(percentEncoded: false).replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    /// `WorktreeCreate`: reads `name`, `cwd` and `session_id` and prints the new copy's path.
    ///
    /// The marker also names the pane from `DRAKKAR_AGENT_ID`, which the hook inherits from its `claude`:
    /// the sidebar lists the copy under that pane's tab, after `/clear` too.
    ///
    /// The name only names the folder and branch, so it never fails the hook: every character outside
    /// `[A-Za-z0-9._-]` becomes `-`, runs of `-` or `.` collapse, leading and trailing `-`/`.` go, `.lock` at the end becomes `-lock`, and it is cut to 80; nothing left gives `wt-<time>`.
    /// The marker keeps the original as `agentName`. A copy made earlier for the same original name is
    /// reused, as Claude Code does for `claude -w <name>`, and its marker then names the session, pane and
    /// Drakkar that asked again; any other folder or branch in the way gets `-2`, `-3`….
    static let createScript = #"""
        #!/bin/sh
        # Drakkar's WorktreeCreate hook, written on every launch. Claude Code reads the copy's path from
        # the last line of stdout, so everything else goes to stderr.
        LC_ALL=C
        input=$(cat)

        field() {
          printf '%s' "$input" | /usr/bin/plutil -extract "$1" raw -o - - 2>/dev/null
        }

        fail() {
          printf 'drakkar worktree-create: %s\n' "$1" >&2
          exit 1
        }

        json() {
          printf '"%s"' "$(printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g')"
        }

        name=$(field name)
        cwd=$(field cwd)
        session=$(field session_id)
        # The original name, minus control characters, for the marker; the safe one for folder and branch.
        original=$(printf '%s' "$name" | LC_ALL=C tr -d '\000-\037\177')
        safe=$(printf '%s' "$name" | LC_ALL=C tr -c 'A-Za-z0-9._-' '-' | LC_ALL=C tr -s '.-' \
          | sed -e 's/^[.-]*//' | cut -c1-80 | sed -e 's/[.-]*$//' -e 's/\.lock$/-lock/')
        if [ -z "$safe" ]; then
          safe=wt-$(date +%s)
        fi
        if [ -z "$original" ]; then
          original=$safe
        fi
        case $session in
          *[!A-Za-z0-9-]*) session= ;;
        esac
        # The Drakkar that wrote this script: its support folder holds the hooks folder.
        instance=$(cd "$(dirname "$0")/.." 2>/dev/null && pwd -P) || instance=
        pane=${\#(ClaudeEnvironment.agentID)-}
        case $pane in
          *[!A-Za-z0-9-]*) pane= ;;
        esac
        case $cwd in
          /*) ;;
          *) fail "no working directory" ;;
        esac
        case $cwd in
          *[[:cntrl:]]*) fail "unsupported working directory" ;;
        esac

        top=$(git -C "$cwd" rev-parse --show-toplevel) || fail "not in a git work tree"
        git -C "$top" rev-parse --verify --quiet 'HEAD^{commit}' >/dev/null || fail "the repository has no commits"
        common=$(git -C "$top" rev-parse --path-format=absolute --git-common-dir) || fail "no git directory"
        main=$(dirname "$common")
        parent_branch=$(git -C "$top" symbolic-ref --short --quiet HEAD) || parent_branch=
        # A copy made in another agent's copy belongs to the workspace that one belongs to: it may go first.
        root=
        top_marker=$(git -C "$top" rev-parse --absolute-git-dir 2>/dev/null)/drakkar.json
        if [ "$(/usr/bin/plutil -extract createdBy raw -o - "$top_marker" 2>/dev/null)" = subagent ]; then
          root=$(/usr/bin/plutil -extract root raw -o - "$top_marker" 2>/dev/null) \
            || root=$(/usr/bin/plutil -extract parent raw -o - "$top_marker" 2>/dev/null) || root=
        fi

        # The original name the copy at $1 was made for, from its marker.
        owner() {
          owner_gitdir=$(git -C "$1" rev-parse --absolute-git-dir 2>/dev/null) || return 1
          /usr/bin/plutil -extract agentName raw -o - "$owner_gitdir/drakkar.json" 2>/dev/null
        }

        # Picks the folder in $1 and the branch with prefix $2: the copy of the same original name is
        # reused; a folder or branch of anything else gets -2, -3...
        place() {
          n=1
          while [ "$n" -le 100 ]; do
            if [ "$n" -eq 1 ]; then
              final=$safe
            else
              final=$safe-$n
            fi
            path=$1/$final
            branch=$2$final
            if [ -e "$path/.git" ]; then
              if [ "$(owner "$path")" = "$original" ]; then
                reuse=1
                return 0
              fi
            elif [ ! -e "$path" ] && ! git -C "$top" show-ref --verify --quiet "refs/heads/$branch"; then
              reuse=
              return 0
            fi
            n=$((n + 1))
          done
          return 1
        }

        # Adds the copy at $path on $branch from the workspace HEAD, unless it is reused.
        add() {
          if [ -n "$reuse" ]; then
            return 0
          fi
          git -C "$top" worktree add -b "$branch" "$path" HEAD >&2
        }

        # Leaves Drakkar's marker in the gitdir of the copy at $path. A reused copy keeps its marker but
        # belongs to the claude, and the Drakkar, that ask for it now: session, pane and instance are rewritten.
        mark() {
          gitdir=$(git -C "$path" rev-parse --absolute-git-dir) || return 1
          if [ -e "$gitdir/drakkar.json" ]; then
            [ -n "$reuse" ] || return 0
            cp "$gitdir/drakkar.json" "$gitdir/drakkar.json.tmp" || return 1
            if [ -n "$session" ]; then
              /usr/bin/plutil -replace sessionID -string "$session" "$gitdir/drakkar.json.tmp" || return 1
            fi
            if [ -n "$pane" ]; then
              /usr/bin/plutil -replace paneID -string "$pane" "$gitdir/drakkar.json.tmp" || return 1
            fi
            if [ -n "$instance" ]; then
              /usr/bin/plutil -replace instance -string "$instance" "$gitdir/drakkar.json.tmp" || return 1
            fi
            mv -f "$gitdir/drakkar.json.tmp" "$gitdir/drakkar.json"
            return
          fi
          start=$(git -C "$path" rev-parse --verify --quiet HEAD) || return 1
          id=$(/usr/bin/uuidgen) || return 1
          {
            printf '{\n'
            printf '  "agentName" : %s,\n' "$(json "$original")"
            printf '  "base" : %s,\n' "$(json "$start")"
            printf '  "branch" : %s,\n' "$(json "$branch")"
            printf '  "createdBy" : "subagent",\n'
            printf '  "id" : %s,\n' "$(json "$id")"
            if [ -n "$instance" ]; then
              printf '  "instance" : %s,\n' "$(json "$instance")"
            fi
            printf '  "name" : %s,\n' "$(json "$final")"
            if [ -n "$pane" ]; then
              printf '  "paneID" : %s,\n' "$(json "$pane")"
            fi
            printf '  "parent" : %s,\n' "$(json "$top")"
            if [ -n "$parent_branch" ]; then
              printf '  "parentBranch" : %s,\n' "$(json "$parent_branch")"
            fi
            printf '  "projectRoot" : %s,\n' "$(json "$main")"
            if [ -n "$root" ]; then
              printf '  "root" : %s,\n' "$(json "$root")"
            fi
            if [ -n "$session" ]; then
              printf '  "sessionID" : %s,\n' "$(json "$session")"
            fi
            printf '  "version" : 1\n'
            printf '}\n'
          } >"$gitdir/drakkar.json.tmp" && mv -f "$gitdir/drakkar.json.tmp" "$gitdir/drakkar.json"
        }

        # Asks Drakkar to link the project's synced files into the copy at $path from $top and, unless the
        # copy is reused, to copy its copy list. Prints nothing; fails when Drakkar did not do it, except for
        # its 202 at its deadline, which comes after the links, and past curl's own: Drakkar may still be
        # linking.
        copy_workspace_files() {
          [ -n "${\#(ClaudeEnvironment.hookURL)-}" ] || return 1
          if [ -n "$reuse" ]; then reused=true; else reused=false; fi
          printf '{"copy":%s,"reused":%s}' "$(json "$path")" "$reused" \
            | curl -s -f --connect-timeout 1 -m \#(copyTimeout) -X POST \
              -H 'Content-Type: application/json' -K /dev/fd/3 --data-binary @- \
              "${\#(ClaudeEnvironment.hookURL)%/*}\#(Route.copy.rawValue)" >/dev/null 2>&1 3<<DRAKKAR_HEADERS
        header = "\#(HookSettings.tokenHeader): ${\#(ClaudeEnvironment.token)-}"
        header = "\#(HookSettings.agentHeader): $pane"
        DRAKKAR_HEADERS
          status=$?
          [ "$status" -eq 0 ] || [ "$status" -eq 28 ]
        }

        \#(AgentFileLinks.shellFunction)

        made=
        folder=${DRAKKAR_AGENT_WORKTREES-}
        case $folder in
          /*) ;;
          *) folder= ;;
        esac
        case $folder in
          *[[:cntrl:]]*) folder= ;;
        esac
        if [ -n "$folder" ] && mkdir -p "$folder"; then
          # Spotlight would index thousands of duplicate files.
          agents=$(dirname "$folder")
          [ -e "$agents/.metadata_never_index" ] || : >"$agents/.metadata_never_index"
          place "$folder" drakkar/ && add && made=1
        fi
        if [ -z "$made" ]; then
          place "$main/.claude/worktrees" worktree- || fail "no free worktree name"
          add || fail "git worktree add failed"
        fi
        mark || printf 'drakkar worktree-create: marker not written\n' >&2
        if ! copy_workspace_files; then
          link_agent_files "$top" "$path" \#(presets) >/dev/null
        fi
        printf '%s\n' "$path"

        """#

    /// `WorktreeRemove`: removes the copy at `worktree_path` when `worktree-create` made it, it is
    /// clean, it is on its own branch (the marker's) and its parent holds every commit it has, then
    /// that branch with `-d`; otherwise leaves both and says why on stderr.
    ///
    /// A detached HEAD keeps the copy unless it is still at the copy's base: `worktree remove` takes
    /// the reflog, the only thing that holds its commits. A branch the agent checked out in the copy
    /// keeps it too, so a branch the hook did not make is never deleted (SEC-5).
    ///
    /// A copy whose agent files differ from their snapshot stays as well: git ignores them, so `worktree
    /// remove` would take edits Drakkar has not carried yet. Only a copy an earlier Drakkar gave its own
    /// copy of them (``AgentFileCopies``) has a snapshot; one without, such as a copy with links, goes by
    /// git alone.
    static let removeScript = #"""
        #!/bin/sh
        # Drakkar's WorktreeRemove hook, written on every launch. It never fails: a copy that holds
        # work stays, and Drakkar shows it.
        LC_ALL=C
        input=$(cat)

        keep() {
          printf 'drakkar worktree-remove: %s\n' "$1" >&2
          exit 0
        }

        path=$(printf '%s' "$input" | /usr/bin/plutil -extract worktree_path raw -o - - 2>/dev/null)
        case $path in
          /*) ;;
          *) keep "no worktree path" ;;
        esac
        [ -d "$path" ] || keep "the worktree is gone"
        gitdir=$(git -C "$path" rev-parse --absolute-git-dir) || keep "not a git worktree"
        common=$(git -C "$path" rev-parse --path-format=absolute --git-common-dir) || keep "not a git worktree"
        [ "$gitdir" != "$common" ] || keep "not a linked worktree"
        marker=$gitdir/drakkar.json

        # One field of the copy's marker; empty when it has none.
        field() {
          /usr/bin/plutil -extract "$1" raw -o - "$marker" 2>/dev/null
        }

        [ "$(field createdBy)" = subagent ] || keep "not a copy Drakkar made"
        own=$(field branch)
        base=$(field base)
        parent=$(field parent)
        main=$(dirname "$common")
        [ -d "$parent" ] || parent=$main
        head=$(git -C "$path" rev-parse --verify --quiet 'HEAD^{commit}') || keep "kept $path: no commit checked out"
        branch=$(git -C "$path" symbolic-ref --short --quiet HEAD) || branch=
        own_tip=
        if [ -n "$own" ]; then
          own_tip=$(git -C "$path" rev-parse --verify --quiet "refs/heads/$own^{commit}") || own_tip=
        fi

        # True when the commit $1 adds nothing to the parent: it is the base or in the parent's HEAD.
        held() {
          [ "$1" = "$base" ] || git -C "$parent" merge-base --is-ancestor "$1" HEAD 2>/dev/null
        }

        # Commits on a detached HEAD live only in the copy's reflog, which goes with it.
        if [ -z "$branch" ]; then
          [ "$head" = "$base" ] || keep "kept $path: its detached HEAD moved from where it started"
        elif [ "$branch" != "$own" ]; then
          keep "kept $path: it is on $branch, not on its own branch $own"
        fi
        held "$head" || keep "kept $path: it has commits $parent lacks"
        if [ -n "$own_tip" ]; then
          held "$own_tip" || keep "kept $path: $own has commits $parent lacks"
        fi

        store=$gitdir/\#(AgentFilesRecord.folderName)
        snapshot=$store/\#(AgentFilesRecord.snapshotFolder)
        record=$store/\#(AgentFilesRecord.fileName)

        # Lists, sorted, the agent files under the folder $1 that the find tests after it match: links
        # are never followed, the entries never carried are left out. Fails when find does.
        agent_files_in() (
          cd "$1" 2>/dev/null || exit 0
          shift
          # One root a line: a root may hold a space.
          IFS='
        '
          for root in $roots; do
            [ -e "$root" ] || [ -L "$root" ] || continue
            found=$(/usr/bin/find "$root" \( \#(neverCompared) \) -prune -o "$@" -print) || exit 1
            [ -z "$found" ] || printf '%s\n' "$found" | /usr/bin/sort
          done
        )

        # True when the agent files git ignores differ from what the copy started with or last carried:
        # other files or links, a file's bytes or a link's target; folders count by what they hold, as in
        # Drakkar. A failed read counts as a change.
        agent_files_changed() {
          [ -f "$record" ] || return 1
          roots=
          n=0
          while root=$(/usr/bin/plutil -extract "roots.$n" raw -o - "$record" 2>/dev/null); do
            roots="$roots$root
        "
            n=$((n + 1))
          done
          for kind in '-type l' '! -type d ! -type l'; do
            # Word splitting makes the find tests of the kind.
            mine=$(agent_files_in "$path" $kind) || return 0
            agreed=$(agent_files_in "$snapshot" $kind) || return 0
            [ "$mine" = "$agreed" ] || return 0
            [ -n "$mine" ] || continue
            printf '%s\n' "$mine" | while IFS= read -r name; do
              if [ "$kind" = '-type l' ]; then
                [ "$(/usr/bin/readlink "$path/$name")" = "$(/usr/bin/readlink "$snapshot/$name")" ] || exit 1
              else
                /usr/bin/cmp -s "$path/$name" "$snapshot/$name" || exit 1
              fi
            done || return 0
          done
          return 1
        }

        if agent_files_changed; then
          keep "kept $path: its agent files changed"
        fi

        git -C "$main" worktree remove "$path" >&2 || keep "kept $path: it has changes"
        if [ -n "$own_tip" ]; then
          # Only the branch the hook made; from the parent, so -d asks whether the parent's branch holds it.
          git -C "$parent" branch -d "$own" >&2 || keep "kept branch $own: not merged"
        fi
        exit 0

        """#

    /// The agent's own files the script links without Drakkar, quoted for the shell.
    private static var presets: String {
        AgentFileSet.claude.roots.map { "'" + $0.replacingOccurrences(of: "'", with: #"'\''"#) + "'" }
            .joined(separator: " ")
    }

    /// `find` operands that match the agent files never compared: the never-carried paths and names.
    private static var neverCompared: String {
        let files = AgentFileSet.claude
        let paths = files.neverCarried.map { "-path '\($0)'" }
        let names = files.ignoredNames.sorted().map { "-name '\($0)'" }
        return (paths + names).joined(separator: " -o ")
    }
}
