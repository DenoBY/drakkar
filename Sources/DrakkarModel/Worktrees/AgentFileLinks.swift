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
/// (the host's `AgentCopyFiller`); without Drakkar the copy has no such root, as in plain Claude Code.
package enum AgentFileLinks {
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
    package static let shellFunction = #"""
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
}
