import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The command hooks that make Claude Code's worktrees (subagents with `isolation: "worktree"`,
/// `claude -w`, EnterWorktree) Drakkar's agent copies.
///
/// `worktree-create` replaces Claude Code's own `git worktree add`: it adds the copy under
/// `DRAKKAR_AGENT_WORKTREES` on `drakkar/<name>` from the workspace HEAD and leaves a marker with
/// `createdBy: subagent` in its gitdir, so the inventory shows it under its workspace. It then posts the
/// copy's path, and whether it reused it, to Drakkar's `POST /copy` (``LocalHookServer``) with the token on
/// a curl config, never in the argument list, and waits a little longer than ``HookLimits/copy``:
/// Drakkar links the project's synced files of the checkout it is made from (``AgentFileLinks``), so the
/// subagent's edits of them land there, and gives a new copy the copied files, answering 202 if it is still
/// copying at its deadline. When Drakkar does not answer that it did (no Drakkar, busy, an unknown pane,
/// links that failed), the script links the agent's own files itself, as Drakkar would without settings;
/// only past curl's own deadline it does not, as Drakkar may still be at it. Without the variable for the
/// copy's folder, or when that fails, it falls back to Claude Code's place `<main>/.claude/worktrees/<name>`
/// on `worktree-<name>`. Claude Code takes the last line of stdout as the path, and a failed hook fails the
/// whole `Agent` call, so the script prints only the path and fails only when no copy could be made anywhere. `worktree-remove` (ExitWorktree only;
/// subagents never send it) removes a copy it made without `--force` and its branch with `-d`, and never
/// fails.
///
/// Anywhere in the folder of a workspace of several repositories (`DRAKKAR_WORKSPACE_GROUP`, read before git
/// is asked, as the folder may be no git work tree), or in a copy of one, the copy is a folder under
/// `DRAKKAR_AGENT_WORKTREES` with a copy of every project of the workspace on one branch: the root's own is
/// the folder when the root is a repository, each other is `<copy>/<project>`; their markers name the
/// workspace (`groupID`), and the root's files come as links. `worktree-remove` takes such a copy whole
/// or not at all.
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
    static let copyTimeout = AgentCopyPost.deadline.components.seconds + 5

    /// The scripts inside `folder`.
    package static func paths(in folder: URL) -> Paths {
        let hooks = folder.appending(path: folderName, directoryHint: .isDirectory)
        return Paths(
            create: hooks.appending(path: "worktree-create", directoryHint: .notDirectory),
            remove: hooks.appending(path: "worktree-remove", directoryHint: .notDirectory)
        )
    }

    /// Writes both scripts into `folder`, replacing those of an earlier launch.
    ///
    /// - Returns: Their paths.
    /// - Throws: ``AgentFileFailure`` when a script cannot be written.
    package static func write(in folder: URL) throws(AgentFileFailure) -> Paths {
        let paths = paths(in: folder)
        try AgentFileFailure.write(Data(createScript.utf8), to: paths.create, mode: 0o700)
        try AgentFileFailure.write(Data(removeScript.utf8), to: paths.remove, mode: 0o700)
        return paths
    }

    /// The hook's command line: the script's path quoted for the shell Claude Code runs it with.
    static func command(_ script: URL) -> String {
        ClaudeHookSettings.command(script.path(percentEncoded: false))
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
        pane=${\#(DrakkarEnvironment.agentID)-}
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

        folder=${DRAKKAR_AGENT_WORKTREES-}
        case $folder in
          /*) ;;
          *) folder= ;;
        esac
        case $folder in
          *[[:cntrl:]]*) folder= ;;
        esac
        group_id=

        # Reads the checkout in $1 the copy is made from: its top, main checkout and branch, and for a copy
        # made in another agent's copy the workspace that one belongs to, as it may go first. Fails with 1
        # outside a work tree, 2 without commits, 3 without a git directory.
        read_parent() {
          top=$(git -C "$1" rev-parse --show-toplevel) || return 1
          git -C "$top" rev-parse --verify --quiet 'HEAD^{commit}' >/dev/null || return 2
          common=$(git -C "$top" rev-parse --path-format=absolute --git-common-dir) || return 3
          main=$(dirname "$common")
          parent_branch=$(git -C "$top" symbolic-ref --short --quiet HEAD) || parent_branch=
          root=
          top_marker=$(git -C "$top" rev-parse --absolute-git-dir 2>/dev/null)/drakkar.json
          if [ "$(/usr/bin/plutil -extract createdBy raw -o - "$top_marker" 2>/dev/null)" = subagent ]; then
            root=$(/usr/bin/plutil -extract root raw -o - "$top_marker" 2>/dev/null) \
              || root=$(/usr/bin/plutil -extract parent raw -o - "$top_marker" 2>/dev/null) || root=
          fi
        }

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
            if [ -n "$group_id" ]; then
              printf '  "groupID" : %s,\n' "$(json "$group_id")"
            fi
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
            printf '  "version" : \#(DrakkarWorktreeMarker.currentVersion)\n'
            printf '}\n'
          } >"$gitdir/drakkar.json.tmp" && mv -f "$gitdir/drakkar.json.tmp" "$gitdir/drakkar.json"
        }

        # Asks Drakkar to link the project's synced files into the copy at $path from $top and, unless the
        # copy is reused, to copy its copy list. Prints nothing; fails when Drakkar did not do it, except for
        # its 202 at its deadline, which comes after the links, and past curl's own: Drakkar may still be
        # linking.
        copy_workspace_files() {
          [ -n "${\#(DrakkarEnvironment.hookURL)-}" ] || return 1
          if [ -n "$reuse" ]; then reused=true; else reused=false; fi
          printf '{"copy":%s,"reused":%s}' "$(json "$path")" "$reused" \
            | curl -s -f --connect-timeout 1 -m \#(copyTimeout) -X POST \
              -H 'Content-Type: application/json' -K /dev/fd/3 --data-binary @- \
              "${\#(DrakkarEnvironment.hookURL)%/*}\#(HookRoute.copy.rawValue)" >/dev/null 2>&1 3<<DRAKKAR_HEADERS
        header = "\#(HookHeader.token): ${\#(DrakkarEnvironment.token)-}"
        header = "\#(HookHeader.agent): $pane"
        DRAKKAR_HEADERS
          status=$?
          [ "$status" -eq 0 ] || [ "$status" -eq 28 ]
        }

        \#(AgentFileLinks.shellFunction)

        # Makes $folder and keeps Spotlight out of it: it would index thousands of duplicate files.
        agents_folder() {
          [ -n "$folder" ] && mkdir -p "$folder" || return 1
          agents=$(dirname "$folder")
          [ -e "$agents/.metadata_never_index" ] || : >"$agents/.metadata_never_index"
        }

        # Runs $1 with each project of $projects, one a line, as its argument, globs off; stops at the first
        # that fails, and fails then.
        each_project() {
          ep_ifs=$IFS
          IFS='
        '
          set -f
          ep_status=0
          for ep_project in $projects; do
            IFS=$ep_ifs
            "$1" "$ep_project" || {
              ep_status=1
              break
            }
          done
          set +f
          IFS=$ep_ifs
          return $ep_status
        }

        # Sets $source to the workspace of several repositories a subagent started in $cwd copies: the folder
        # DRAKKAR_WORKSPACE_GROUP names when $cwd is inside it, or a copy of that workspace under $folder when
        # $cwd is inside one. Fails for any other place.
        group_source() {
          gs_group=${\#(WorkspaceEnvironment.group)-}
          case $gs_group in
            /*) ;;
            *) return 1 ;;
          esac
          case $gs_group in
            *[[:cntrl:]]*) return 1 ;;
          esac
          gs_group=$(cd "$gs_group" 2>/dev/null && pwd -P) || return 1
          gs_cwd=$(cd "$cwd" 2>/dev/null && pwd -P) || return 1
          case $gs_cwd/ in
            "$gs_group"/*)
              source=$gs_group
              return 0
              ;;
          esac
          [ -n "$folder" ] || return 1
          gs_agents=$(cd "$folder" 2>/dev/null && pwd -P) || return 1
          case $gs_cwd in
            "$gs_agents"/*) ;;
            *) return 1 ;;
          esac
          gs_rest=${gs_cwd#"$gs_agents"/}
          source=$gs_agents/${gs_rest%%/*}
          group_projects
          group_id=
          each_project group_id_of
          [ -n "$group_id" ]
        }

        # Sets $projects to the projects of $source, one a line: `.` for the folder itself when it is a git
        # work tree, then each folder on its first level that is one, links left out.
        group_projects() {
          projects=
          if [ -e "$source/.git" ]; then
            projects=.
          fi
          for gp_entry in "$source"/* "$source"/.[!.]* "$source"/..?*; do
            [ -d "$gp_entry" ] && [ ! -L "$gp_entry" ] && [ -e "$gp_entry/.git" ] || continue
            gp_name=${gp_entry##*/}
            case $gp_name in
              *[[:cntrl:]]*) continue ;;
            esac
            projects="$projects${projects:+
        }$gp_name"
          done
        }

        # Takes the workspace's id from the marker of the project $1 of $source until one has it.
        group_id_of() {
          [ -z "$group_id" ] || return 0
          gi_gitdir=$(git -C "$source/$1" rev-parse --absolute-git-dir 2>/dev/null) || return 0
          group_id=$(/usr/bin/plutil -extract groupID raw -o - "$gi_gitdir/drakkar.json" 2>/dev/null) || group_id=
          return 0
        }

        # The original name the copy of a workspace at $1 was made for, from the marker of one of its projects.
        group_owner() {
          if [ -e "$1/.git" ]; then
            owner "$1"
            return
          fi
          for go_entry in "$1"/* "$1"/.[!.]* "$1"/..?*; do
            [ -d "$go_entry" ] && [ ! -L "$go_entry" ] && [ -e "$go_entry/.git" ] || continue
            owner "$go_entry" && return 0
          done
          return 1
        }

        # Picks the folder in $folder and the branch drakkar/<name> free in every project, as place does.
        group_place() {
          n=1
          while [ "$n" -le 100 ]; do
            if [ "$n" -eq 1 ]; then
              final=$safe
            else
              final=$safe-$n
            fi
            path=$folder/$final
            branch=drakkar/$final
            if [ -e "$path" ] || [ -L "$path" ]; then
              if [ "$(group_owner "$path")" = "$original" ]; then
                reuse=1
                return 0
              fi
            elif each_project branch_free; then
              reuse=
              return 0
            fi
            n=$((n + 1))
          done
          return 1
        }

        # True when the project $1 of $source has no branch $branch.
        branch_free() {
          ! git -C "$source/$1" show-ref --verify --quiet "refs/heads/$branch"
        }

        # The copy of the project $1 of $source in the copy at $path.
        member_copy() {
          if [ "$1" = . ]; then
            printf '%s' "$path"
          else
            printf '%s' "$path/$1"
          fi
        }

        # Adds the copy of the project $1 on $branch from its HEAD, noting it for take_back.
        add_member() {
          git -C "$source/$1" worktree add -b "$branch" "$(member_copy "$1")" HEAD >&2 || return 1
          added="$1${added:+
        }$added"
        }

        # Removes the copy of the project $1 the hook just added, without --force, and its branch.
        take_back() {
          git -C "$source/$1" worktree remove "$(member_copy "$1")" >&2
          git -C "$source/$1" branch -D "$branch" >&2
          return 0
        }

        # Adds a copy of every project of $source under $path, the folder's own first, as the others go inside
        # it; when one fails, those added go again, newest first, and it fails.
        group_add() {
          [ -z "$reuse" ] || return 0
          added=
          if [ ! -e "$source/.git" ]; then
            mkdir "$path" || return 1
          fi
          each_project add_member && return 0
          projects=$added
          each_project take_back
          rmdir "$path" 2>/dev/null
          return 1
        }

        # Links into the copy at $path what the links of $source lead to, the root's files, where git does not
        # see the link; and from a folder without git its own files, such as the agent files and its copies of
        # the root's, so their edits land in the workspace. The projects' worktrees get copies of their own.
        group_links() {
          for gl_entry in "$source"/* "$source"/.[!.]* "$source"/..?*; do
            [ -L "$gl_entry" ] || continue
            gl_link=$path/${gl_entry##*/}
            [ ! -e "$gl_link" ] && [ ! -L "$gl_link" ] || continue
            ln -s "$(/usr/bin/readlink "$gl_entry")" "$gl_link" || continue
            if [ -e "$path/.git" ] && ! git -C "$path" check-ignore -q -- "${gl_entry##*/}"; then
              /bin/rm -f "${gl_link:?}"
            fi
          done
          [ ! -e "$source/.git" ] || return 0
          for gl_entry in "$source"/* "$source"/.[!.]* "$source"/..?*; do
            gl_name=${gl_entry##*/}
            [ -e "$gl_entry" ] && [ ! -L "$gl_entry" ] || continue
            [ ! -e "$gl_entry/.git" ] && [ ! -L "$gl_entry/.git" ] || continue
            case $gl_name in
              .DS_Store | '\#(DrakkarFolder.name)' | '\#(PlainRootCopies.notesName)') continue ;;
            esac
            [ ! -e "$path/$gl_name" ] && [ ! -L "$path/$gl_name" ] || continue
            ln -s "$gl_entry" "$path/$gl_name"
          done
        }

        # Marks the copy of the project $1 and gives it its project's files, as for a copy of one repository.
        finish_member() {
          read_parent "$source/$1" || return 0
          fm_copy=$path
          path=$(member_copy "$1")
          mark || printf 'drakkar worktree-create: marker not written\n' >&2
          if ! copy_workspace_files; then
            link_agent_files "$top" "$path" \#(presets) >/dev/null
          fi
          path=$fm_copy
          return 0
        }

        # A copy of a workspace of several repositories holds a copy of each of its projects: the subagent
        # works on all of them, as the workspace's agent does.
        if group_source; then
          group_projects
          group_id=
          each_project group_id_of
          if [ -n "$projects" ] && agents_folder && group_place && group_add; then
            group_links
            each_project finish_member
            printf '%s\n' "$path"
            exit 0
          fi
          group_id=
          printf 'drakkar worktree-create: no copy of the workspace %s\n' "$source" >&2
        fi

        read_parent "$cwd"
        case $? in
          0) ;;
          1) fail "not in a git work tree" ;;
          2) fail "the repository has no commits" ;;
          *) fail "no git directory" ;;
        esac

        made=
        if agents_folder; then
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
    /// keeps it too, so a branch the hook did not make is never deleted (SEC-5). A HEAD that moved
    /// between the checks and the removal keeps it as well.
    ///
    /// A copy whose agent files differ from their snapshot stays as well: git ignores them, so `worktree
    /// remove` would take edits Drakkar has not carried yet. Only a copy an earlier Drakkar gave its own
    /// copy of them (the host's `AgentFileCopies`) has a snapshot; one without, such as a copy with links, goes by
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

        # Says why a copy stays.
        say() {
          printf 'drakkar worktree-remove: %s\n' "$1" >&2
        }

        path=$(printf '%s' "$input" | /usr/bin/plutil -extract worktree_path raw -o - - 2>/dev/null)
        case $path in
          /*) ;;
          *) keep "no worktree path" ;;
        esac
        [ -d "$path" ] || keep "the worktree is gone"

        # One field of the copy's marker; empty when it has none.
        field() {
          /usr/bin/plutil -extract "$1" raw -o - "$marker" 2>/dev/null
        }

        # True when the commit $1 adds nothing to the parent: it is the base or in the parent's HEAD.
        held() {
          [ "$1" = "$base" ] || git -C "$parent" merge-base --is-ancestor "$1" HEAD 2>/dev/null
        }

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
            mine=$(agent_files_in "$copy" $kind) || return 0
            agreed=$(agent_files_in "$snapshot" $kind) || return 0
            [ "$mine" = "$agreed" ] || return 0
            [ -n "$mine" ] || continue
            printf '%s\n' "$mine" | while IFS= read -r name; do
              if [ "$kind" = '-type l' ]; then
                [ "$(/usr/bin/readlink "$copy/$name")" = "$(/usr/bin/readlink "$snapshot/$name")" ] || exit 1
              else
                /usr/bin/cmp -s "$copy/$name" "$snapshot/$name" || exit 1
              fi
            done || return 0
          done
          return 1
        }

        # Checks the copy at $1 and reads what removing it needs; says why and fails when it is not a copy the
        # hook made or holds work.
        check() {
          copy=$1
          gitdir=$(git -C "$copy" rev-parse --absolute-git-dir) || {
            say "not a git worktree"
            return 1
          }
          common=$(git -C "$copy" rev-parse --path-format=absolute --git-common-dir) || {
            say "not a git worktree"
            return 1
          }
          [ "$gitdir" != "$common" ] || {
            say "not a linked worktree"
            return 1
          }
          marker=$gitdir/drakkar.json
          [ "$(field createdBy)" = subagent ] || {
            say "not a copy Drakkar made"
            return 1
          }
          own=$(field branch)
          base=$(field base)
          parent=$(field parent)
          main=$(dirname "$common")
          [ -d "$parent" ] || parent=$main
          head=$(git -C "$copy" rev-parse --verify --quiet 'HEAD^{commit}') || {
            say "kept $copy: no commit checked out"
            return 1
          }
          branch=$(git -C "$copy" symbolic-ref --short --quiet HEAD) || branch=
          own_tip=
          if [ -n "$own" ]; then
            own_tip=$(git -C "$copy" rev-parse --verify --quiet "refs/heads/$own^{commit}") || own_tip=
          fi
          # Commits on a detached HEAD live only in the copy's reflog, which goes with it.
          if [ -z "$branch" ]; then
            [ "$head" = "$base" ] || {
              say "kept $copy: its detached HEAD moved from where it started"
              return 1
            }
          elif [ "$branch" != "$own" ]; then
            say "kept $copy: it is on $branch, not on its own branch $own"
            return 1
          fi
          held "$head" || {
            say "kept $copy: it has commits $parent lacks"
            return 1
          }
          if [ -n "$own_tip" ]; then
            held "$own_tip" || {
              say "kept $copy: $own has commits $parent lacks"
              return 1
            }
          fi
          store=$gitdir/\#(AgentFilesRecord.folderName)
          snapshot=$store/\#(AgentFilesRecord.snapshotFolder)
          record=$store/\#(AgentFilesRecord.fileName)
          if agent_files_changed; then
            say "kept $copy: its agent files changed"
            return 1
          fi
        }

        # Removes the copy check read last, then the branch the hook made for it; keeps it when its HEAD moved
        # since check read it: a commit made meanwhile may hold work its parent lacks.
        remove_checked() {
          now=$(git -C "$copy" rev-parse --verify --quiet 'HEAD^{commit}') || now=
          now_branch=$(git -C "$copy" symbolic-ref --short --quiet HEAD) || now_branch=
          [ "$now" = "$head" ] && [ "$now_branch" = "$branch" ] || {
            say "kept $copy: its HEAD moved since it was checked"
            return 1
          }
          git -C "$main" worktree remove "$copy" >&2 || {
            say "kept $copy: it has changes"
            return 1
          }
          if [ -n "$own_tip" ]; then
            # Only the branch the hook made; from the parent, so -d asks whether the parent's branch holds it.
            git -C "$parent" branch -d "$own" >&2 || say "kept branch $own: not merged"
          fi
          return 0
        }

        # The id of the workspace of several repositories the copy at $1 is a project's copy of; empty for
        # any other.
        group_of() {
          go_gitdir=$(git -C "$1" rev-parse --absolute-git-dir 2>/dev/null) || return 0
          /usr/bin/plutil -extract groupID raw -o - "$go_gitdir/drakkar.json" 2>/dev/null
          return 0
        }

        if [ -e "$path/.git" ] && [ -z "$(group_of "$path")" ]; then
          check "$path" || exit 0
          remove_checked
          exit 0
        fi

        # A copy of a workspace of several repositories: the copies of all its projects go, or none. The
        # projects' copies inside it first, the folder's own last.
        copies=
        for entry in "$path"/* "$path"/.[!.]* "$path"/..?*; do
          [ -d "$entry" ] && [ ! -L "$entry" ] && [ -e "$entry/.git" ] || continue
          [ -n "$(group_of "$entry")" ] || keep "kept $path: ${entry##*/} is no copy of its workspace"
          copies="$copies$entry
        "
        done
        if [ -e "$path/.git" ]; then
          copies="$copies$path
        "
        fi
        [ -n "$copies" ] || keep "not a git worktree"
        if [ ! -e "$path/.git" ]; then
          for entry in "$path"/* "$path"/.[!.]* "$path"/..?*; do
            [ -e "$entry" ] || [ -L "$entry" ] || continue
            [ -L "$entry" ] || [ -e "$entry/.git" ] || keep "kept $path: it holds ${entry##*/} of its own"
          done
        fi
        old_ifs=$IFS
        IFS='
        '
        set -f
        set -- $copies
        set +f
        IFS=$old_ifs
        for each in "$@"; do
          check "$each" || exit 0
        done
        for each in "$@"; do
          check "$each" && remove_checked || exit 0
        done
        if [ -d "$path" ] && [ ! -e "$path/.git" ]; then
          # Only the links the hook made are left: the root's files and the agent files of the workspace.
          for entry in "$path"/* "$path"/.[!.]* "$path"/..?*; do
            [ -L "$entry" ] && /bin/rm -f "${entry:?}"
          done
          rmdir "$path" 2>/dev/null || keep "kept $path: it holds files of its own"
        fi
        exit 0

        """#

    /// The agent's own files the script links without Drakkar, quoted for the shell.
    private static var presets: String {
        ClaudeAgent.files.roots.map(ClaudeHookSettings.command)
            .joined(separator: " ")
    }

    /// `find` operands that match the agent files never compared: the never-carried paths and names.
    private static var neverCompared: String {
        let files = AgentDefinitions.known.registry.fileSets
        let paths = files.flatMap(\.neverCarried).map { path in
            guard path.contains("*"), let slash = path.lastIndex(of: "/") else { return "-path '\(path)'" }
            return "-path '\(path)' ! -path '\(path[..<slash])/*/*'"
        }
        let names = Set(files.flatMap(\.ignoredNames)).sorted().map { "-name '\($0)'" }
        return (paths + names).joined(separator: " -o ")
    }
}
