/// `state.json` files as the app before this Mac's host wrote them, in format 4, and what the app made of them after it
/// changed the preferences of a project: the host writes the same.
enum StateSamples {
    /// A file without preferences.
    static let withoutPreferences = #"""
        {"version": 4, "projects": [{"id": "4BF56343-3BA6-896F-931B-D3202DD16BBE",
          "root": "file:///Users/dev/Projects/sundial/", "name": "sundial"}], "groups": [],
         "windows": [{"projects": [{"root": "file:///Users/dev/Projects/sundial/", "workspaces": []}]}]}
        """#

    /// ``withoutPreferences`` after sundial's entry got a branch type.
    static let withoutPreferencesChanged = #"""
        {
          "closedProjects" : [

          ],
          "groups" : [

          ],
          "panels" : {
            "dialogs" : {

            }
          },
          "projectPreferences" : [
            {
              "approvedCommands" : [

              ],
              "commandsCheckScripts" : false,
              "drakkarFolderKeptLocal" : false,
              "excludedFolders" : [

              ],
              "favouriteBranches" : [

              ],
              "favouriteSessions" : [

              ],
              "favouritesOnly" : false,
              "hideSharedDatabaseWarning" : false,
              "includedFolders" : [

              ],
              "languageServersAllowed" : false,
              "lastBranchType" : "fix",
              "pendingSyncPaths" : [

              ],
              "removedPresets" : [

              ],
              "root" : "file:///Users/dev/Projects/sundial/",
              "skippedCommands" : [

              ],
              "unstarredBranches" : [

              ],
              "workspaceNames" : {

              },
              "workspaceSetupAnswered" : false
            }
          ],
          "projects" : [
            {
              "id" : "4BF56343-3BA6-896F-931B-D3202DD16BBE",
              "name" : "sundial",
              "root" : "file:///Users/dev/Projects/sundial/"
            }
          ],
          "version" : 4,
          "windows" : [
            {
              "projects" : [
                {
                  "root" : "file:///Users/dev/Projects/sundial/",
                  "workspaces" : [

                  ]
                }
              ]
            }
          ],
          "workspaceGroups" : [

          ]
        }
        """#

    /// ``withoutPreferencesChanged`` after the host kept a workspace of several repositories too; the record as the app's
    /// `WorkspaceGroup` before the host encoded it.
    static let withoutPreferencesChangedWithGroup = #"""
        {
          "closedProjects" : [

          ],
          "groups" : [

          ],
          "panels" : {
            "dialogs" : {

            }
          },
          "projectPreferences" : [
            {
              "approvedCommands" : [

              ],
              "commandsCheckScripts" : false,
              "drakkarFolderKeptLocal" : false,
              "excludedFolders" : [

              ],
              "favouriteBranches" : [

              ],
              "favouriteSessions" : [

              ],
              "favouritesOnly" : false,
              "hideSharedDatabaseWarning" : false,
              "includedFolders" : [

              ],
              "languageServersAllowed" : false,
              "lastBranchType" : "fix",
              "pendingSyncPaths" : [

              ],
              "removedPresets" : [

              ],
              "root" : "file:///Users/dev/Projects/sundial/",
              "skippedCommands" : [

              ],
              "unstarredBranches" : [

              ],
              "workspaceNames" : {

              },
              "workspaceSetupAnswered" : false
            }
          ],
          "projects" : [
            {
              "id" : "4BF56343-3BA6-896F-931B-D3202DD16BBE",
              "name" : "sundial",
              "root" : "file:///Users/dev/Projects/sundial/"
            }
          ],
          "version" : 4,
          "windows" : [
            {
              "projects" : [
                {
                  "root" : "file:///Users/dev/Projects/sundial/",
                  "workspaces" : [

                  ]
                }
              ]
            }
          ],
          "workspaceGroups" : [
            {
              "branch" : "drakkar/ws-1",
              "createdBy" : "agent",
              "folder" : "file:///Users/dev/Projects/shop/.worktrees/shop-1a2b/ws-1/",
              "id" : "6D3B7C1E-0000-4000-8000-000000000001",
              "members" : [
                {
                  "base" : "main",
                  "project" : "file:///Users/dev/Projects/shop/api/",
                  "worktree" : "file:///Users/dev/Projects/shop/.worktrees/shop-1a2b/ws-1/api/"
                }
              ],
              "name" : "ws-1",
              "root" : "file:///Users/dev/Projects/shop/",
              "task" : "Fix the cart"
            }
          ]
        }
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

    /// ``withPreferences`` after sundial's entry lost its setup and favourites and got a branch type, and the entry of
    /// notes was dropped.
    static let withPreferencesChanged = #"""
        {
          "closedProjects" : [

          ],
          "groups" : [
            {
              "isCollapsed" : false,
              "name" : "Work"
            }
          ],
          "panels" : {
            "dialogs" : {

            }
          },
          "projectPreferences" : [
            {
              "approvedCommands" : [

              ],
              "commandsCheckScripts" : false,
              "drakkarFolderKeptLocal" : false,
              "excludedFolders" : [

              ],
              "favouriteBranches" : [

              ],
              "favouriteSessions" : [

              ],
              "favouritesOnly" : false,
              "hideSharedDatabaseWarning" : false,
              "includedFolders" : [

              ],
              "languageServersAllowed" : false,
              "lastBranchType" : "fix",
              "pendingSyncPaths" : [
                ".env"
              ],
              "removedPresets" : [

              ],
              "root" : "file:///Users/dev/Projects/sundial/",
              "skippedCommands" : [

              ],
              "unstarredBranches" : [

              ],
              "workspaceNames" : {
                "/Users/dev/Projects/sundial/.worktrees/ws-1" : "fix noon"
              },
              "workspaceSetupAnswered" : false
            }
          ],
          "projects" : [
            {
              "id" : "4BF56343-3BA6-896F-931B-D3202DD16BBE",
              "name" : "sundial",
              "root" : "file:///Users/dev/Projects/sundial/"
            },
            {
              "id" : "4EE7A27F-54BA-8491-BA80-F63F20CFE519",
              "name" : "notes",
              "root" : "file:///Users/dev/notes/"
            }
          ],
          "version" : 4,
          "windows" : [

          ],
          "workspaceGroups" : [

          ]
        }
        """#
}
