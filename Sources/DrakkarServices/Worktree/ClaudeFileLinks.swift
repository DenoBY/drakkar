import Foundation
import os

/// Links the main checkout's ignored `CLAUDE.md` and the contents of its ignored `.claude/` into a new
/// workspace or agent copy, so Claude there runs with the project's instructions, skills and settings.
///
/// `git worktree add` checks out tracked files only. One POSIX `sh` function does it for both ways a
/// copy is made: ``GitWorktreeManager`` runs it for a workspace, and `worktree-create`
/// (``WorktreeHooks``) carries it for an agent copy, which Claude Code makes without Drakkar.
///
/// Every removal treats the result as links: a rename moves them, `git worktree remove` and
/// `FileManager.removeItem` unlink them, and ``WorkspaceCopier`` never copies through one.
enum ClaudeFileLinks {
    private static let log = Logger(subsystem: "dev.drakkar", category: "worktree")

    /// `link_claude_files <main checkout> <new copy>`: never fails, says nothing on stdout.
    ///
    /// `CLAUDE.md` becomes one link when it exists in the main checkout, git ignores it there and in the
    /// copy (whose `.gitignore` is its branch's), and the copy has nothing by that name. `.claude` is
    /// never one link: git's `.claude/` pattern matches only folders, and a link would show as an
    /// untracked file. The copy gets a real `.claude/` instead, kept only when git ignores it there too,
    /// and in it a link to each entry of the main checkout's it lacks, except `worktrees` (Claude Code's
    /// own copies) and `settings.local.json` (per workspace: the copy step copies it, setup may change
    /// it). A `.claude/` the copy step made is filled the same way, so what it copied stays a copy; one
    /// with tracked files (a branch that keeps part of it in git) gets nothing, so the files an agent
    /// adds there stay visible to git. Links always name the main checkout's originals, never the links
    /// of the workspace a copy is made from, and a copy inside the main checkout's `.claude` gets no
    /// `.claude`: that would be a loop.
    static let shellFunction = #"""
        link_claude_files() {
          link_main=$(cd "$1" 2>/dev/null && pwd -P) || return 0
          link_copy=$(cd "$2" 2>/dev/null && pwd -P) || return 0
          if [ -e "$link_main/CLAUDE.md" ] && [ ! -e "$link_copy/CLAUDE.md" ] && [ ! -L "$link_copy/CLAUDE.md" ] &&
            git -C "$link_main" check-ignore -q -- CLAUDE.md && git -C "$link_copy" check-ignore -q -- CLAUDE.md; then
            ln -s "$link_main/CLAUDE.md" "$link_copy/CLAUDE.md"
          fi
          link_source=$link_main/.claude
          link_folder=$link_copy/.claude
          [ -d "$link_source" ] || return 0
          link_real=$(cd "$link_source" && pwd -P) || return 0
          case $link_copy/ in
            "$link_source"/* | "$link_real"/*) return 0 ;;
          esac
          git -C "$link_main" check-ignore -q -- .claude || return 0
          if [ -L "$link_folder" ]; then
            return 0
          elif [ -e "$link_folder" ]; then
            [ -d "$link_folder" ] && [ -z "$(git -C "$link_copy" ls-files -- ':(literal).claude')" ] || return 0
            git -C "$link_copy" check-ignore -q -- .claude || return 0
          else
            mkdir "$link_folder" || return 0
            if ! git -C "$link_copy" check-ignore -q -- .claude; then
              rmdir "$link_folder"
              return 0
            fi
          fi
          for link_entry in "$link_source"/* "$link_source"/.[!.]* "$link_source"/..?*; do
            link_name=${link_entry##*/}
            [ -e "$link_entry" ] || [ -L "$link_entry" ] || continue
            [ ! -e "$link_folder/$link_name" ] && [ ! -L "$link_folder/$link_name" ] || continue
            case $link_name in
              worktrees | settings.local.json) continue ;;
            esac
            ln -s "$link_entry" "$link_folder/$link_name"
          done
          return 0
        }
        """#

    /// Runs ``shellFunction`` for a workspace that was just added.
    ///
    /// - Parameters:
    ///   - project: Root of the main checkout.
    ///   - copy: The new worktree.
    ///   - runner: Runs `/bin/sh`.
    @concurrent
    static func link(from project: URL, into copy: URL, runner: any ProcessRunner) async {
        let script = shellFunction + "\nlink_claude_files \"$1\" \"$2\"\n"
        do {
            let result = try await runner.run(
                ProcessRequest(
                    executable: "/bin/sh",
                    arguments: [
                        "-c", script, "sh", project.path(percentEncoded: false), copy.path(percentEncoded: false),
                    ],
                    environment: ["GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0"],
                    timeout: .seconds(30)
                )
            )
            if !result.succeeded {
                log.error("Linking CLAUDE.md and .claude failed: \(result.stderrText, privacy: .private)")
            }
        } catch {
            // Claude in the workspace then runs without the ignored instructions, as before the links.
            log.error("Linking CLAUDE.md and .claude failed: \(error.localizedDescription, privacy: .private)")
        }
    }
}
