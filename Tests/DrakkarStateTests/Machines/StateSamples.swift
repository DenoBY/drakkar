/// `state.json` files as the app wrote them in format 4, before this Mac's host kept its part in files of its own.
enum StateSamples {
    /// A file without preferences.
    static let withoutPreferences = #"""
        {"version": 4, "projects": [{"id": "4BF56343-3BA6-896F-931B-D3202DD16BBE",
          "root": "file:///Users/dev/Projects/sundial/", "name": "sundial"}], "groups": [],
         "windows": [{"projects": [{"root": "file:///Users/dev/Projects/sundial/", "workspaces": []}]}]}
        """#

    /// ``withoutPreferences`` with a workspace of several repositories the host kept.
    static let withGroup = #"""
        {"version": 4, "projects": [{"id": "4BF56343-3BA6-896F-931B-D3202DD16BBE",
          "root": "file:///Users/dev/Projects/sundial/", "name": "sundial"}], "groups": [],
         "windows": [{"projects": [{"root": "file:///Users/dev/Projects/sundial/", "workspaces": []}]}],
         "workspaceGroups": [
           {"branch": "drakkar/ws-1", "createdBy": "agent",
            "folder": "file:///Users/dev/Projects/shop/.worktrees/shop-1a2b/ws-1/",
            "id": "6D3B7C1E-0000-4000-8000-000000000001",
            "members": [{"base": "main", "project": "file:///Users/dev/Projects/shop/api/",
              "worktree": "file:///Users/dev/Projects/shop/.worktrees/shop-1a2b/ws-1/api/"}],
            "name": "ws-1", "root": "file:///Users/dev/Projects/shop/", "task": "Fix the cart"}
         ]}
        """#

    /// A file with preferences: keys of earlier builds, a value of another type and an entry without a root.
    static let withPreferences = #"""
        {"version": 4, "projects": [{"id": "4BF56343-3BA6-896F-931B-D3202DD16BBE",
          "root": "file:///Users/dev/Projects/sundial/", "name": "sundial"},
          {"id": "4EE7A27F-54BA-8491-BA80-F63F20CFE519", "root": "file:///Users/dev/notes/", "name": "notes"}],
         "groups": [{"name": "Work", "isCollapsed": false}],
         "windows": [],
         "projectPreferences": [
           {"root": "file:///Users/dev/Projects/sundial/", "setupCommand": "uv sync",
            "approvedCommandHashes": ["0123"], "pendingSyncPaths": [".env"], "favouriteSessions": ["s1"],
            "workspaceNames": {"/Users/dev/Projects/sundial/.worktrees/ws-1": "fix noon"}},
           {"root": "file:///Users/dev/notes/", "flow": "writing", "languageServersAllowed": "yes"},
           {"setupCommand": "no root"}
         ]}
        """#
}
