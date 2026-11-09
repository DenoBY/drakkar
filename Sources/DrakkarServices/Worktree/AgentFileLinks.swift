import DrakkarModel
import Foundation
import os

/// Gives an agent copy links to the synced files (``WorkspaceCopyList/syncedRoots``) the project keeps out
/// of git in the checkout it is made from, so the subagent's edits land there at once.
///
/// A copy of them (the host's `AgentFileCopies`, as a workspace gets) would keep a subagent's edits of skills and
/// notes in the copy until its branch is merged with commits of its own, and hold the copy from cleanup
/// meanwhile. A linked copy has no snapshot or record: Drakkar never syncs it, and removing it removes
/// the links only.
///
/// A link git sees would be committed by a `git add -A` in the copy, and merging that commit replaces the
/// parent's ignored folder with the link, losing what it held. So a root gets a link only when git's
/// ignore rules in the copy hide the link itself (`.claude` or `/.claude`, not the folder-only
/// `.claude/`); Drakkar writes no `info/exclude` line for it. Such a root is cloned instead
/// (``LocalWorkspaceFileTools``); without Drakkar the copy has no such root, as in plain Claude Code.
enum AgentFileLinks {
    private static let log = Logger(subsystem: "dev.drakkar", category: "worktree")

    /// `link_agent_files <parent> <new copy> <root>...`: never fails; prints on stdout, each followed by
    /// a NUL, the roots it took back because git would see the link.
    ///
    /// Each root the parent has and does not track gets a link in the copy to its real path, when the
    /// copy has nothing by that name, does not track it, and git ignores the link there: a link git would
    /// list as untracked goes again (removing a link never touches what it points to). A copy inside the
    /// root it would link to (Claude Code's place in `.claude`) gets no link: it would loop. A reused copy
    /// an earlier Drakkar gave its own agent files (the host's `AgentFileCopies`, a `drakkar-agent-files` folder in
    /// its gitdir) gets none either: a link beside its own files would look like an edit on both sides of
    /// the carry. A root inside a folder, such as `docs/private`, gets the folders above it, unless one of
    /// them is a link in the copy: the link would land outside it.
    static let shellFunction = #"""
        link_agent_files() {
          al_parent=$(cd "$1" 2>/dev/null && pwd -P) || return 0
          al_copy=$(cd "$2" 2>/dev/null && pwd -P) || return 0
          shift 2
          al_gitdir=$(git -C "$al_copy" rev-parse --absolute-git-dir 2>/dev/null) || return 0
          al_store=$al_gitdir/\#(AgentFilesRecord.folderName)
          [ ! -e "$al_store" ] && [ ! -L "$al_store" ] || return 0
          for al_root in "$@"; do
            link_agent_root "$al_root" || printf 'drakkar worktree-create: no link for %s\n' "$al_root" >&2
          done
          return 0
        }

        # Links the root $1 of the copy to the parent's; succeeds when there is nothing to link.
        link_agent_root() {
          al_source=$al_parent/$1
          al_link=$al_copy/$1
          [ -e "$al_source" ] || return 0
          [ ! -e "$al_link" ] && [ ! -L "$al_link" ] || return 0
          al_real=$(/usr/bin/readlink -f "$al_source") || return 1
          case $al_copy/ in
            "$al_source"/* | "$al_real"/*) return 0 ;;
          esac
          [ -z "$(git -C "$al_parent" ls-files -- ":(literal)$1")" ] || return 0
          [ -z "$(git -C "$al_copy" ls-files -- ":(literal)$1")" ] || return 0
          al_rest=$1
          al_at=$al_copy
          while :; do
            case $al_rest in
              */*) ;;
              *) break ;;
            esac
            al_at=$al_at/${al_rest%%/*}
            al_rest=${al_rest#*/}
            [ ! -L "$al_at" ] || return 1
          done
          mkdir -p "$(dirname "$al_link")" || return 1
          ln -s "$al_real" "$al_link" || return 1
          # A link git sees would be committed by `git add -A`; `.claude/` matches folders only.
          git -C "$al_copy" check-ignore -q -- "$1" && return 0
          rm -f "$al_link"
          printf 'drakkar worktree-create: no link for %s: git would see it\n' "$1" >&2
          printf '%s\0' "$1"
        }
        """#

    /// Runs ``shellFunction`` for an agent copy.
    ///
    /// - Parameters:
    ///   - parent: The checkout the copy was made from.
    ///   - copy: The agent copy.
    ///   - roots: The paths to link, normalized (``WorkspaceCopyList/syncedRoots``); passed as arguments,
    ///     never written into the script.
    ///   - runner: Runs `/bin/sh`.
    /// - Returns: The roots not linked because git would see the link; `nil` when the script failed or
    ///   timed out, and some roots may have no link.
    @concurrent
    static func link(parent: URL, copy: URL, roots: [String], runner: any ProcessRunner) async -> [String]? {
        // A glob or a step out of the checkout is no path to link.
        let roots = roots.map(WorkspaceCopyList.normalizedPath).filter(WorkspaceCopyList.namesOnePath)
        guard !roots.isEmpty else { return [] }
        let script = shellFunction + "\nlink_agent_files \"$@\"\n"
        do {
            let result = try await runner.run(
                ProcessRequest(
                    executable: "/bin/sh",
                    arguments: [
                        "-c", script, "sh", parent.path(percentEncoded: false), copy.path(percentEncoded: false),
                    ] + roots,
                    environment: ["GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0"],
                    timeout: .seconds(60)
                )
            )
            if !result.stderrText.isEmpty {
                log.info("Linking synced files: \(result.stderrText, privacy: .private)")
            }
            // The function never fails: another status is the shell's own failure.
            guard result.succeeded else {
                log.error("Linking synced files failed with status \(result.status)")
                return nil
            }
            return result.stdoutText.split(separator: "\0").map(String.init).filter(roots.contains)
        } catch {
            log.error("Linking synced files failed: \(error.localizedDescription, privacy: .private)")
            return nil
        }
    }
}
