import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

@Suite("App state ownership", .hangGuard)
struct AppStateOwnershipTests {
    static let root = URL(filePath: "/Users/dev/Projects/sundial/", directoryHint: .isDirectory)
    static let worktree = root.appending(path: ".worktrees/ws-1/", directoryHint: .isDirectory)

    static let windowState = AppState(
        projects: [Project(root: root, group: "Work", lastOpened: Date(timeIntervalSince1970: 1_000))],
        groups: [ProjectGroup(name: "Work"), ProjectGroup(name: "Empty", isCollapsed: true)],
        windows: [
            WindowLayout(
                frame: WindowFrame(x: 10, y: 20, width: 1400, height: 900),
                projects: [
                    ProjectLayout(
                        root: root,
                        workspaces: [
                            WorkspaceLayout(
                                path: worktree,
                                tabs: [
                                    TabLayout(
                                        title: "fix noon",
                                        content: .pane(PaneState(kind: .claude, directory: worktree, sessionID: "s-1"))
                                    )
                                ],
                                selectedTab: 0
                            )
                        ],
                        selectedWorkspace: worktree,
                        mode: "review"
                    )
                ],
                selectedProject: root
            )
        ],
        closedProjects: [ProjectLayout(root: URL(filePath: "/Users/dev/notes/", directoryHint: .isDirectory))],
        panels: PanelSizes(
            sidebarWidth: 260,
            askPanelWidth: 320,
            dialogs: ["commit": DialogSize(width: 700, height: 500)]
        ),
        scratch: ScratchState(
            currentSession: "s-9",
            sessions: [
                ScratchSessionRecord(
                    id: "s-9",
                    folder: URL(filePath: "/Users/dev/scratch/", directoryHint: .isDirectory)
                )
            ]
        ),
        trashedProjects: [
            TrashedProjectRecord(
                id: UUID(uuidString: "6F9619FF-8B86-4011-B42D-00C04FC964FF") ?? UUID(),
                project: Project(root: URL(filePath: "/Users/dev/old/", directoryHint: .isDirectory)),
                index: 1,
                purgeAt: Date(timeIntervalSince1970: 2_000)
            )
        ]
    )

    static let preferences = [
        ProjectPreferences(
            root: root,
            setupCommand: "uv sync",
            workspaceNames: [worktree.path(percentEncoded: false): "fix noon"]
        )
    ]

    static let groups = [
        WorkspaceGroup(
            id: UUID(uuidString: "1F2E3D4C-5B6A-4978-8695-A4B3C2D1E0F9") ?? UUID(),
            name: "ws-2",
            branch: "feature/payments",
            root: root,
            folder: URL(filePath: "/Users/dev/.drakkar/worktrees/sundial/ws-2/", directoryHint: .isDirectory),
            members: [
                WorkspaceGroup.Member(
                    project: root.appending(path: "api", directoryHint: .isDirectory),
                    worktree: URL(
                        filePath: "/Users/dev/.drakkar/worktrees/sundial/ws-2/api/",
                        directoryHint: .isDirectory
                    ),
                    base: "main"
                )
            ]
        )
    ]

    /// `state.json` as the store wrote this state before the window's and the host's parts were apart.
    static let formatFour = #"""
        {
          "closedProjects" : [
            {
              "root" : "file:///Users/dev/notes/",
              "workspaces" : [

              ]
            }
          ],
          "groups" : [
            {
              "isCollapsed" : false,
              "name" : "Work"
            },
            {
              "isCollapsed" : true,
              "name" : "Empty"
            }
          ],
          "panels" : {
            "askPanelWidth" : 320,
            "dialogs" : {
              "commit" : {
                "height" : 500,
                "width" : 700
              }
            },
            "sidebarWidth" : 260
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
              "pendingSyncPaths" : [

              ],
              "removedPresets" : [

              ],
              "root" : "file:///Users/dev/Projects/sundial/",
              "setupCommand" : "uv sync",
              "skippedCommands" : [

              ],
              "unstarredBranches" : [

              ],
              "workspaceNames" : {
                "/Users/dev/Projects/sundial/.worktrees/ws-1/" : "fix noon"
              },
              "workspaceSetupAnswered" : false
            }
          ],
          "projects" : [
            {
              "group" : "Work",
              "id" : "4BF56343-3BA6-896F-931B-D3202DD16BBE",
              "lastOpened" : -978306200,
              "name" : "sundial",
              "root" : "file:///Users/dev/Projects/sundial/"
            }
          ],
          "scratch" : {
            "currentSession" : "s-9",
            "sessions" : [
              {
                "folder" : "file:///Users/dev/scratch/",
                "id" : "s-9"
              }
            ]
          },
          "trashedProjects" : [
            {
              "id" : "6F9619FF-8B86-4011-B42D-00C04FC964FF",
              "index" : 1,
              "project" : {
                "id" : "E78576ED-AA2F-878F-8048-1D4DA1142B73",
                "name" : "old",
                "root" : "file:///Users/dev/old/"
              },
              "purgeAt" : -978305200
            }
          ],
          "version" : 4,
          "windows" : [
            {
              "frame" : {
                "height" : 900,
                "width" : 1400,
                "x" : 10,
                "y" : 20
              },
              "projects" : [
                {
                  "mode" : "review",
                  "root" : "file:///Users/dev/Projects/sundial/",
                  "selectedWorkspace" : "file:///Users/dev/Projects/sundial/.worktrees/ws-1/",
                  "workspaces" : [
                    {
                      "path" : "file:///Users/dev/Projects/sundial/.worktrees/ws-1/",
                      "selectedTab" : 0,
                      "tabs" : [
                        {
                          "content" : {
                            "pane" : {
                              "directory" : "file:///Users/dev/Projects/sundial/.worktrees/ws-1/",
                              "kind" : "claude",
                              "sessionID" : "s-1"
                            }
                          },
                          "title" : "fix noon"
                        }
                      ]
                    }
                  ]
                }
              ],
              "selectedProject" : "file:///Users/dev/Projects/sundial/"
            }
          ],
          "workspaceGroups" : [
            {
              "branch" : "feature/payments",
              "createdBy" : "user",
              "folder" : "file:///Users/dev/.drakkar/worktrees/sundial/ws-2/",
              "id" : "1F2E3D4C-5B6A-4978-8695-A4B3C2D1E0F9",
              "members" : [
                {
                  "base" : "main",
                  "project" : "file:///Users/dev/Projects/sundial/api/",
                  "worktree" : "file:///Users/dev/.drakkar/worktrees/sundial/ws-2/api/"
                }
              ],
              "name" : "ws-2",
              "root" : "file:///Users/dev/Projects/sundial/"
            }
          ]
        }
        """#

    private static func stateText(in folder: TempFolder) throws -> String {
        try String(contentsOf: folder.url.appending(path: "state.json"), encoding: .utf8)
    }

    @Test("The window's and the host's saves write the same bytes as one state did")
    func sameBytes() async throws {
        let folder = try TempFolder()
        let store = FileAppStateStore(folder: AppSupportFolder(url: folder.url))
        try await store.save(Self.windowState)
        try await store.savePreferences(Self.preferences)
        try await store.saveGroups(Self.groups)
        #expect(try Self.stateText(in: folder) == Self.formatFour)

        let written = try TempFolder()
        try FileAppStateStore.write(
            Self.windowState,
            host: ThisMacHostState(projectPreferences: Self.preferences, workspaceGroups: Self.groups),
            in: AppSupportFolder(url: written.url)
        )
        #expect(try Self.stateText(in: written) == Self.formatFour)
    }

    @Test("A file of format 4 reads into the window's part and the host's, and writes back byte for byte")
    func readsBothParts() async throws {
        let folder = try TempFolder()
        _ = try folder.write(Self.formatFour, to: "state.json")
        let store = FileAppStateStore(folder: AppSupportFolder(url: folder.url))
        #expect(await store.loadPreferences() == Self.preferences)
        #expect(await store.loadGroups() == Self.groups)
        let window = try #require(try await store.load())
        #expect(window == Self.windowState)
        try await store.save(window)
        #expect(try Self.stateText(in: folder) == Self.formatFour)
    }

    @Test("The window's save leaves the host's part as the host wrote it")
    func windowKeepsHostPart() async throws {
        let folder = try TempFolder()
        let app = AppSupportFolder(url: folder.url)
        let store = FileAppStateStore(folder: app)
        try await store.savePreferences(Self.preferences)
        try await store.saveGroups(Self.groups)
        try await store.save(AppState())
        try await store.save(Self.windowState)

        let next = FileAppStateStore(folder: app)
        #expect(await next.loadPreferences() == Self.preferences)
        #expect(await next.loadGroups() == Self.groups)
        #expect(try await next.load() == Self.windowState)
    }

    @Test("The host's saves leave the window's part as the window saved it")
    func hostKeepsWindowPart() async throws {
        let folder = try TempFolder()
        let app = AppSupportFolder(url: folder.url)
        let store = FileAppStateStore(folder: app)
        try await store.save(Self.windowState)
        try await store.savePreferences([])
        try await store.saveGroups(Self.groups)
        try await store.saveGroups([])

        let next = FileAppStateStore(folder: app)
        #expect(try await next.load() == Self.windowState)
        #expect(await next.loadPreferences().isEmpty)
        #expect(await next.loadGroups().isEmpty)
    }

    @Test("A newer file another Drakkar wrote after the read is not written over by either side")
    func newerSinceRead() async throws {
        let folder = try TempFolder()
        let store = FileAppStateStore(folder: AppSupportFolder(url: folder.url))
        try await store.save(Self.windowState)
        let newer = #"{"version": 5, "projects": [], "groups": [], "windows": []}"#
        let file = try folder.write(newer, to: "state.json")
        let path = file.path(percentEncoded: false)

        await #expect(throws: PersistenceError.unsupportedVersion(path: path, version: 5)) {
            try await store.save(Self.windowState)
        }
        try await store.saveGroups(Self.groups)
        #expect(try Self.stateText(in: folder) == newer)
    }
}
