import DrakkarCore
import Foundation

/// The command hooks that make Claude Code's worktrees (subagents with `isolation: "worktree"`,
/// `claude -w`, EnterWorktree) Drakkar's agent copies.
///
/// `worktree-create` replaces Claude Code's own `git worktree add`: it adds the copy under
/// `DRAKKAR_AGENT_WORKTREES` on `drakkar/<name>` from the workspace HEAD and leaves a marker with
/// `createdBy: subagent` in its gitdir, so the inventory shows it under its workspace. Without the
/// variable, or when that fails, it falls back to Claude Code's place `<main>/.claude/worktrees/<name>`
/// on `worktree-<name>`. Claude Code takes the last line of stdout as the path, and a failed hook
/// fails the whole `Agent` call, so the script prints only the path and fails only when no copy could
/// be made anywhere. `worktree-remove` (ExitWorktree only; subagents never send it) removes a copy
/// it made without `--force` and its branch with `-d`, and never fails.
///
/// Both are POSIX `sh` with every value quoted, read the hook input with `/usr/bin/plutil` and run
/// only `git`. They hold no secret; they are owner-only like the shim.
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
    /// A name outside `[A-Za-z0-9._-]`, or one git would not take as a branch component, is refused.
    /// An existing copy at the path is reused, as Claude Code does for `claude -w <name>`.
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
        case $name in
          '' | *[!A-Za-z0-9._-]* | .* | *..* | *. | *.lock | -*) fail "unsupported worktree name" ;;
        esac
        case $session in
          *[!A-Za-z0-9-]*) session= ;;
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

        # Adds the copy $1 on branch $2 from the workspace HEAD; an existing copy is reused, an
        # existing branch checked out.
        add() {
          if [ -e "$1/.git" ]; then
            return 0
          fi
          if git -C "$top" show-ref --verify --quiet "refs/heads/$2"; then
            git -C "$top" worktree add "$1" "$2" >&2
          else
            git -C "$top" worktree add -b "$2" "$1" HEAD >&2
          fi
        }

        # Leaves Drakkar's marker in the gitdir of copy $1 on branch $2, unless it has one.
        mark() {
          gitdir=$(git -C "$1" rev-parse --absolute-git-dir) || return 1
          [ ! -e "$gitdir/drakkar.json" ] || return 0
          start=$(git -C "$1" rev-parse --verify --quiet HEAD) || return 1
          id=$(/usr/bin/uuidgen) || return 1
          {
            printf '{\n'
            printf '  "agentName" : %s,\n' "$(json "$name")"
            printf '  "base" : %s,\n' "$(json "$start")"
            printf '  "branch" : %s,\n' "$(json "$2")"
            printf '  "createdBy" : "subagent",\n'
            printf '  "id" : %s,\n' "$(json "$id")"
            printf '  "name" : %s,\n' "$(json "$name")"
            printf '  "parent" : %s,\n' "$(json "$top")"
            if [ -n "$parent_branch" ]; then
              printf '  "parentBranch" : %s,\n' "$(json "$parent_branch")"
            fi
            printf '  "projectRoot" : %s,\n' "$(json "$main")"
            if [ -n "$session" ]; then
              printf '  "sessionID" : %s,\n' "$(json "$session")"
            fi
            printf '  "version" : 1\n'
            printf '}\n'
          } >"$gitdir/drakkar.json.tmp" && mv -f "$gitdir/drakkar.json.tmp" "$gitdir/drakkar.json"
        }

        made=
        folder=${DRAKKAR_AGENT_WORKTREES-}
        case $folder in
          /*) ;;
          *) folder= ;;
        esac
        case $folder in
          *[[:cntrl:]]*) folder= ;;
        esac
        if [ -n "$folder" ]; then
          path=$folder/$name
          branch=drakkar/$name
          if mkdir -p "$folder"; then
            # Spotlight would index thousands of duplicate files.
            agents=$(dirname "$folder")
            [ -e "$agents/.metadata_never_index" ] || : >"$agents/.metadata_never_index"
            add "$path" "$branch" && made=1
          fi
        fi
        if [ -z "$made" ]; then
          path=$main/.claude/worktrees/$name
          branch=worktree-$name
          add "$path" "$branch" || fail "git worktree add failed"
        fi
        mark "$path" "$branch" || printf 'drakkar worktree-create: marker not written\n' >&2
        printf '%s\n' "$path"

        """#

    /// `WorktreeRemove`: removes the copy at `worktree_path` when `worktree-create` made it and it is
    /// clean, and its branch when it is merged; otherwise leaves both and says why on stderr.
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
        made_by=$(/usr/bin/plutil -extract createdBy raw -o - "$marker" 2>/dev/null)
        [ "$made_by" = subagent ] || keep "not a copy Drakkar made"
        parent=$(/usr/bin/plutil -extract parent raw -o - "$marker" 2>/dev/null)
        main=$(dirname "$common")
        [ -d "$parent" ] || parent=$main
        branch=$(git -C "$path" symbolic-ref --short --quiet HEAD) || branch=

        git -C "$main" worktree remove "$path" >&2 || keep "kept $path: it has changes"
        if [ -n "$branch" ]; then
          # From the parent, so -d asks whether the parent's branch holds it.
          git -C "$parent" branch -d "$branch" >&2 || keep "kept branch $branch: not merged"
        fi
        exit 0

        """#
}
