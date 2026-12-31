import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

@Suite("state.json of format 4, which held this Mac's host's part too", .hangGuard)
struct AppStateFormatFourTests {
    static let root = URL(filePath: "/Users/dev/Projects/sundial/", directoryHint: .isDirectory)
    static let worktree = root.appending(path: ".worktrees/ws-1/", directoryHint: .isDirectory)

    /// The id the banners of the window without tabs named, which its one session's tab takes.
    static let formerScratchWindow = UUID(uuidString: "5C7A1E90-3BD4-4F62-9A11-C82E704DB635") ?? UUID()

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
                        mode: "workspaces",
                        rightPanels: ["changes"]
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
            tabs: [
                ScratchTabRecord(
                    id: formerScratchWindow,
                    kind: .agent,
                    session: "s-9",
                    folder: URL(filePath: "/Users/dev/scratch/", directoryHint: .isDirectory)
                )
            ],
            activeTab: formerScratchWindow,
            sessions: [
                ScratchSessionRecord(
                    id: "s-9",
                    agent: .claude,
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

    /// `state.json` as v0.4.0 wrote this state, with the projects' preferences and a workspace group of this Mac's
    /// host beside it.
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

    private static func json(_ text: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    @Test("It reads into the window's state; the first save writes today's format without the host's part")
    func readsAndSavesTodaysFormat() async throws {
        let folder = try TempFolder()
        _ = try folder.write(Self.formatFour, to: "state.json")
        let store = FileAppStateStore(folder: AppSupportFolder(url: folder.url))
        let window = try #require(try await store.load())
        #expect(window == Self.windowState)
        try await store.save(window)

        // Review was a mode there: it opens as the Changes panel of Workspaces.
        let panel = Self.formatFour.replacing(
            #""mode" : "review","#,
            with: #""mode" : "workspaces", "rightPanels" : ["changes"],"#
        )
        .replacing(#""lastOpened" : -978306200"#, with: #""lastOpened" : "1970-01-01T00:16:40.000Z""#)
        .replacing(#""purgeAt" : -978305200"#, with: #""purgeAt" : "1970-01-01T00:33:20.000Z""#)
        guard case .object(var expected) = try Self.json(panel) else {
            Issue.record("The sample is not an object")
            return
        }
        expected["projectPreferences"] = nil
        expected["workspaceGroups"] = nil
        expected["version"] = .number(8)
        if case .object(var scratch)? = expected["scratch"], let session = scratch.removeValue(forKey: "currentSession")
        {
            let tab = JSONValue.string(Self.formerScratchWindow.uuidString)
            scratch["activeTab"] = tab
            scratch["tabs"] = .array([
                .object([
                    "id": tab, "kind": .string("agent"), "session": session,
                    "folder": .string("file:///Users/dev/scratch/"),
                ])
            ])
            if case .array(let sessions)? = scratch["sessions"] {
                scratch["sessions"] = .array(
                    sessions.map { session in
                        guard case .object(var fields) = session else { return session }
                        fields["agent"] = .string("claude")
                        return .object(fields)
                    }
                )
            }
            expected["scratch"] = .object(scratch)
        }
        #expect(try Self.json(Self.stateText(in: folder)) == .object(expected))
        let copy = folder.url.appending(path: "state.v4.json")
        #expect(try String(contentsOf: copy, encoding: .utf8) == Self.formatFour)
        #expect(try await FileAppStateStore(folder: AppSupportFolder(url: folder.url)).load() == Self.windowState)
    }

    @Test("A store told to keep the file reads it and leaves it as it was")
    func keptFileIsNotWritten() async throws {
        let folder = try TempFolder()
        _ = try folder.write(Self.formatFour, to: "state.json")
        let store = FileAppStateStore(folder: AppSupportFolder(url: folder.url), keepsFile: true)
        #expect(try await store.load() == Self.windowState)
        try await store.save(AppState())
        #expect(try Self.stateText(in: folder) == Self.formatFour)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.url.path(percentEncoded: false))
        #expect(names == ["state.json"])
    }

    @Test("A newer file another Drakkar wrote after the read is not written over")
    func newerSinceRead() async throws {
        let folder = try TempFolder()
        let store = FileAppStateStore(folder: AppSupportFolder(url: folder.url))
        try await store.save(Self.windowState)
        let newer = #"{"version": 9, "projects": [], "groups": [], "windows": []}"#
        let file = try folder.write(newer, to: "state.json")
        let path = file.path(percentEncoded: false)

        await #expect(throws: PersistenceError.unsupportedVersion(path: path, version: 9)) {
            try await store.save(Self.windowState)
        }
        try await store.save(Self.windowState)
        #expect(try Self.stateText(in: folder) == newer)
    }
}
