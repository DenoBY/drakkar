import DrakkarCore

/// Gives an agent copy links to the agent files (``AgentFileSet``) that git ignores in the checkout it is
/// made from, so the subagent's edits land there at once.
///
/// A copy of them (``AgentFileCopies``, as a workspace gets) would keep a subagent's edits of skills and
/// notes in the copy until its branch is merged with commits of its own, and hold the copy from cleanup
/// meanwhile. A linked copy has no snapshot or record: Drakkar never syncs it, and removing it removes
/// the links only.
enum AgentFileLinks {
    /// `link_agent_files <parent> <new copy>`: never fails, says nothing on stdout.
    ///
    /// Each root the parent has and git ignores there gets a link in the copy to its real path, when the
    /// copy has nothing by that name, does not track it and ignores it as what it is (`.claude/` matches
    /// a folder only). A link git does not ignore then (a symlink is no folder) gets `/<root>` in the
    /// repository's `info/exclude`, once; a link git still sees goes again, so it never shows in status.
    /// A copy inside the root it would link to (Claude Code's place in `.claude`) gets no link: it would
    /// loop. A reused copy an earlier Drakkar gave its own agent files (``AgentFileCopies``, a
    /// `drakkar-agent-files` folder in its gitdir) gets none either: a link beside its own files would
    /// look like an edit on both sides of the carry.
    static let shellFunction = #"""
        link_agent_files() {
          al_parent=$(cd "$1" 2>/dev/null && pwd -P) || return 0
          al_copy=$(cd "$2" 2>/dev/null && pwd -P) || return 0
          al_gitdir=$(git -C "$al_copy" rev-parse --absolute-git-dir 2>/dev/null) || return 0
          al_store=$al_gitdir/\#(AgentFilesRecord.folderName)
          [ ! -e "$al_store" ] && [ ! -L "$al_store" ] || return 0
          for al_root in \#(roots); do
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
          git -C "$al_parent" check-ignore -q -- "$1" || return 0
          [ -z "$(git -C "$al_copy" ls-files -- ":(literal)$1")" ] || return 0
          al_kind=$1
          [ ! -d "$al_real" ] || al_kind=$1/
          git -C "$al_copy" check-ignore -q -- "$al_kind" || return 0
          ln -s "$al_real" "$al_link" || return 1
          git -C "$al_copy" check-ignore -q -- "$1" && return 0
          exclude_agent_root "$1"
          git -C "$al_copy" check-ignore -q -- "$1" && return 0
          rm -f "$al_link"
          return 1
        }

        # Adds /$1 to the repository's info/exclude unless the line is there.
        exclude_agent_root() {
          al_exclude=$(git -C "$al_copy" rev-parse --path-format=absolute --git-path info/exclude) || return 1
          ! /usr/bin/grep -qxF "/$1" "$al_exclude" 2>/dev/null || return 0
          mkdir -p "$(dirname "$al_exclude")" || return 1
          if [ -s "$al_exclude" ] && [ -n "$(/usr/bin/tail -c 1 "$al_exclude")" ]; then
            printf '\n' >>"$al_exclude" || return 1
          fi
          printf '/%s\n' "$1" >>"$al_exclude"
        }
        """#

    /// The agent whose files the copies link: only Claude in this version.
    private static let files = AgentFileSet.claude

    private static var roots: String { files.roots.joined(separator: " ") }
}
