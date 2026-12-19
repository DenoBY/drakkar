import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Gives a new workspace its own copy of the synced files that git ignores (the project's synced roots,
/// ``WorkspaceCopyList/syncedRoots``), from its base, and records them as the snapshot ``AgentFilesSync``
/// carries edits against.
///
/// `git worktree add` checks out tracked files only, so a project that keeps `CLAUDE.md` and `.claude/`
/// out of git gave its workspaces no instructions or skills. The host runs this POSIX `sh` function for each new
/// workspace; an agent copy gets links instead.
///
/// Everything it writes is a copy (a clone where the disk can), so an agent in the workspace edits only
/// its files; the main checkout's change only when Merge carries a merged workspace's edits back.
enum AgentFileCopies {
    /// `provide_agent_files <base> <new copy> <root>...`: says nothing on stdout; fails when git or the disk did,
    /// with their words on stderr, keeping what it copied and recorded by then.
    ///
    /// The base is the checkout the copy is made from: the main checkout, or a workspace whose own agent
    /// files have a record (`AF_BASE_SYNCED` set). A workspace without one (made with links by an earlier
    /// Drakkar, or by hand) gives way to the main checkout, and the copy gets no record: it is never synced.
    ///
    /// A file root such as `CLAUDE.md` is taken when git ignores it in both and the workspace does not
    /// track it; it is copied when the base has it and the workspace has nothing by that name. A folder
    /// root such as `.claude` gets a real folder, not one copy: git's `.claude/` pattern matches only
    /// folders. The folder is kept only when git ignores it in the workspace too, and gets a copy of each
    /// entry of the base's it lacks, except the set's never-carried ones (the agent's own copies, the
    /// per-workspace `settings.local.json` the copy step copies). A folder with tracked files (a branch
    /// keeps part of it in git) gets nothing, so what an agent adds there stays visible to git; a
    /// workspace inside the base's folder root gets no folder root: that would loop. A root inside a
    /// folder, such as `docs/private`, gets the folders above it, unless one of them is a link in the
    /// workspace: a write there would land outside it.
    ///
    /// The snapshot holds what the workspace starts with of each entry the base has, the copy step's
    /// version where it made one, in `<gitdir>/drakkar-agent-files/` beside Drakkar's marker, with
    /// `state.json` (``AgentFilesRecord``): its HEAD, where it forked from the base's HEAD. A worktree
    /// that already has the folder is left as it is. Agent copies an earlier Drakkar made this way keep
    /// their snapshot and are synced as before.
    ///
    /// With `AF_STORE` set the copy is the folder of a workspace without git, from a base without git: every
    /// root the base has is taken, and the snapshot and record go to `AF_STORE` (``WorkspaceNotes``).
    ///
    /// - Parameters:
    ///   - files: The agent whose record the copies get, and whose never-carried entries are never copied.
    ///   - clones: Whether `cp` clones (`-c`, macOS): elsewhere it makes plain copies.
    /// - Returns: The function's text.
    static func shellFunction(files: AgentFileSet, clones: Bool) -> String {
        #"""
        provide_agent_files() {
          af_base=$(cd "$1" 2>/dev/null && pwd -P) || return 0
          af_copy=$(cd "$2" 2>/dev/null && pwd -P) || return 0
          shift 2
          af_plain=${AF_STORE-}
          if [ -n "$af_plain" ]; then
            af_store=$af_plain
            af_main=$af_base
          else
            af_common=$(git -C "$af_copy" rev-parse --path-format=absolute --git-common-dir) || return 1
            af_main=$(cd "$(dirname "$af_common")" && pwd -P) || return 1
            af_gitdir=$(git -C "$af_copy" rev-parse --absolute-git-dir) || return 1
            af_store=$af_gitdir/\#(AgentFilesRecord.folderName)
          fi
          [ ! -e "$af_store" ] && [ ! -L "$af_store" ] || return 0
          af_sync=1
          af_failed=
          if [ "$af_base" != "$af_main" ] && [ -z "${AF_BASE_SYNCED-}" ]; then
            af_base=$af_main
            af_sync=
          fi
          # A base without agent files gives the copy nothing: no folder, no record, nothing to sync.
          af_any=
          for af_root in "$@"; do
            if [ -e "$af_base/$af_root" ] || [ -L "$af_base/$af_root" ]; then af_any=1; fi
          done
          [ -n "$af_any" ] || return 0
          af_took=
          af_new=$af_store.new
          rm -rf "$af_new"
          af_snapshot=$af_new/\#(AgentFilesRecord.snapshotFolder)
          mkdir -p "$af_snapshot" || return 1
          af_list=
          for af_root in "$@"; do
            agent_files_plain "$af_root" || continue
            if [ -d "$af_base/$af_root" ]; then
              provide_agent_folder "$af_root" || continue
            else
              provide_agent_file "$af_root" || continue
            fi
            af_list="$af_list${af_list:+, }$(agent_files_json "$af_root")"
          done
          if [ -z "$af_sync" ] || [ -z "$af_list" ] || [ -z "$af_took" ]; then
            rm -rf "$af_new"
            [ -z "$af_failed" ]
            return
          fi
          af_tip=$(git -C "$af_copy" rev-parse --verify --quiet HEAD) || af_tip=
          af_head=$(git -C "$af_base" rev-parse --verify --quiet HEAD) || af_head=
          af_fork=
          if [ -n "$af_tip" ] && [ -n "$af_head" ]; then
            af_fork=$(git -C "$af_copy" merge-base "$af_tip" "$af_head" 2>/dev/null) || af_fork=
          fi
          {
            printf '{\n'
            printf '  "agent" : "\#(files.agent)",\n'
            printf '  "base" : %s,\n' "$(agent_files_json "$af_base")"
            printf '  "baseTip" : %s,\n' "$(agent_files_json "$af_fork")"
            printf '  "copyTip" : %s,\n' "$(agent_files_json "$af_tip")"
            printf '  "roots" : [%s],\n' "$af_list"
            printf '  "version" : \#(AgentFilesRecord.currentVersion)\n'
            printf '}\n'
          } >"$af_new/\#(AgentFilesRecord.fileName)" && mv "$af_new" "$af_store" || {
            rm -rf "$af_new"
            return 1
          }
          [ -z "$af_failed" ]
        }

        # True when git ignores $2 in the checkout $1. A git that fails leaves the root out and fails the run.
        agent_files_ignored() {
          git -C "$1" check-ignore -q -- "$2"
          af_status=$?
          [ "$af_status" -le 1 ] || af_failed=1
          [ "$af_status" -eq 0 ]
        }

        # True when the copy tracks nothing under $1. A git that fails leaves the root out and fails the run.
        agent_files_untracked() {
          af_tracked=$(git -C "$af_copy" ls-files -- ":(literal)$1") || {
            af_failed=1
            return 1
          }
          [ -z "$af_tracked" ]
        }

        # True when no folder above the root $1 is a link in the copy: a write there would land outside it.
        agent_files_plain() {
          af_rest=$1
          af_at=$af_copy
          while :; do
            case $af_rest in
              */*) ;;
              *) return 0 ;;
            esac
            af_at=$af_at/${af_rest%%/*}
            af_rest=${af_rest#*/}
            [ ! -L "$af_at" ] || return 1
          done
        }

        agent_files_json() {
          printf '"%s"' "$(printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g')"
        }

        # Copies $1 to $2 as it is, links included, a clone where the disk can (cp falls back to a copy),
        # leaving out every folder that holds a .git: a repository of its own has its own history.
        agent_files_copy() {
          if [ -d "$1" ] && [ ! -L "$1" ]; then
            if [ -e "$1/.git" ] || [ -L "$1/.git" ]; then
              return 0
            fi
            if [ -n "$(find "$1" -mindepth 2 -name .git -print 2>/dev/null | head -n 1)" ]; then
              mkdir "$2" || return 1
              for af_part in "$1"/* "$1"/.[!.]* "$1"/..?*; do
                [ -e "$af_part" ] || [ -L "$af_part" ] || continue
                agent_files_copy "$af_part" "$2/${af_part##*/}"
              done
              return 0
            fi
          fi
          cp \#(clones ? "-cpPR" : "-pPR") "$1" "$2" 2>/dev/null
        }

        provide_agent_file() {
          if [ -z "$af_plain" ]; then
            agent_files_ignored "$af_base" "$1" && agent_files_ignored "$af_copy" "$1" || return 1
            agent_files_untracked "$1" || return 1
          fi
          if [ -e "$af_base/$1" ] || [ -L "$af_base/$1" ]; then
            if [ ! -e "$af_copy/$1" ] && [ ! -L "$af_copy/$1" ]; then
              mkdir -p "$(dirname "$af_copy/$1")" && agent_files_copy "$af_base/$1" "$af_copy/$1"
            fi
            mkdir -p "$(dirname "$af_snapshot/$1")" && agent_files_copy "$af_copy/$1" "$af_snapshot/$1"
            if [ -e "$af_snapshot/$1" ] || [ -L "$af_snapshot/$1" ]; then af_took=1; fi
          fi
          return 0
        }

        provide_agent_folder() {
          af_source=$af_base/$1
          af_folder=$af_copy/$1
          af_real=$(cd "$af_source" && pwd -P) || return 1
          case $af_copy/ in
            "$af_source"/* | "$af_real"/*) return 1 ;;
          esac
          [ -n "$af_plain" ] || agent_files_ignored "$af_base" "$1" || return 1
          if [ -L "$af_folder" ]; then
            return 1
          elif [ -e "$af_folder" ]; then
            [ -d "$af_folder" ] || return 1
            if [ -z "$af_plain" ]; then
              agent_files_untracked "$1" || return 1
              agent_files_ignored "$af_copy" "$1" || return 1
            fi
          else
            mkdir -p "$(dirname "$af_folder")" && mkdir "$af_folder" || return 1
            if [ -z "$af_plain" ] && ! agent_files_ignored "$af_copy" "$1"; then
              rmdir "$af_folder"
              return 1
            fi
          fi
          mkdir -p "$af_snapshot/$1" || return 1
          for af_entry in "$af_source"/* "$af_source"/.[!.]* "$af_source"/..?*; do
            af_name=${af_entry##*/}
            [ -e "$af_entry" ] || [ -L "$af_entry" ] || continue
            case $1/$af_name in
              \#(neverCopied(files))) continue ;;
            esac
            if [ ! -e "$af_folder/$af_name" ] && [ ! -L "$af_folder/$af_name" ]; then
              agent_files_copy "$af_entry" "$af_folder/$af_name"
            fi
            agent_files_copy "$af_folder/$af_name" "$af_snapshot/$1/$af_name"
            if [ -e "$af_snapshot/$1/$af_name" ] || [ -L "$af_snapshot/$1/$af_name" ]; then af_took=1; fi
          done
          # A folder root that is a link in the base is copied, but its edits would go through the link.
          [ ! -L "$af_source" ]
        }
        """#
    }

    /// `case` patterns of the entries a folder root's copy leaves out.
    private static func neverCopied(_ files: AgentFileSet) -> String {
        (files.neverCarried + files.ignoredNames.sorted().map { "*/" + $0 }).joined(separator: " | ")
    }

    /// Runs ``shellFunction(files:clones:)`` for a workspace that was just added.
    ///
    /// - Parameters:
    ///   - base: The checkout it was made from: the main checkout or the parent workspace.
    ///   - copy: The new worktree.
    ///   - roots: The paths to sync, normalized (``WorkspaceCopyList/syncedRoots``); passed as arguments,
    ///     never written into the script.
    ///   - files: The agent whose record the copies get (``shellFunction(files:clones:)``).
    ///   - platform: Runs `/bin/sh`; on macOS `cp` clones.
    @concurrent
    static func provide(
        from base: URL,
        into copy: URL,
        roots: [String],
        files: AgentFileSet,
        platform: any HostPlatform
    ) async {
        // A glob or a step out of the checkout is no path to sync.
        let roots = roots.map(WorkspaceCopyList.normalizedPath).filter(WorkspaceCopyList.namesOnePath)
        guard !roots.isEmpty else { return }
        let clones = platform.system.os == "macos"
        let script = shellFunction(files: files, clones: clones) + "\nprovide_agent_files \"$@\"\n"
        var environment = ["GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0"]
        // Read here rather than by git in the script, where a git that failed took the main checkout without a word.
        let baseStore = AgentFilesSync.linkedGitdir(of: base)?
            .appending(path: AgentFilesRecord.folderName, directoryHint: .isDirectory)
        if let baseStore, AgentFilesSync.hasRecordFile(in: baseStore) {
            environment["AF_BASE_SYNCED"] = "1"
        }
        if let notes = WorkspaceNotes.folder(of: copy) {
            do {
                try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
            } catch {
                platform.log.error("No notes for the agent files", error: error)
                return
            }
            environment["AF_STORE"] = notes.appending(path: AgentFilesRecord.folderName).path(percentEncoded: false)
        }
        do {
            let result = try await platform.processes.run(
                ProcessRequest(
                    executable: "/bin/sh",
                    arguments: [
                        "-c", script, "sh", base.path(percentEncoded: false), copy.path(percentEncoded: false),
                    ] + roots,
                    environment: environment,
                    timeout: .seconds(120)
                )
            )
            if !result.succeeded {
                platform.log.error("Copying the agent files failed", detail: result.stderrText)
            }
        } catch {
            // The agent in the workspace then runs without the ignored instructions.
            platform.log.error("Copying the agent files failed", detail: String(describing: error))
        }
    }
}
