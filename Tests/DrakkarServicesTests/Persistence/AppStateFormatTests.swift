import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

/// `state.json` of format 4: projects with their ids, places and servers' tabs, Scratch on a machine; a file of format
/// 3, as Drakkar before remote mode wrote it, is not read and stays as it is.
@Suite("App state of format 4", .hangGuard)
struct AppStateFormatTests {
    /// A `state.json` of format 3 as Drakkar before remote mode wrote it: every part it keeps, filled.
    static let formatThree = #"""
        {
          "closedProjects" : [
            {
              "root" : "file:///Users/dev/notes/",
              "workspaces" : [
                {
                  "path" : "file:///Users/dev/notes/",
                  "tabs" : [

                  ]
                }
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
            "dialogs" : {
              "commit" : {
                "height" : 500,
                "width" : 700
              }
            },
            "gitLogHeight" : 300,
            "sidebarWidth" : 260
          },
          "projectPreferences" : [
            {
              "approvedCommands" : [
                {
                  "files" : {

                  },
                  "setup" : "npm ci"
                }
              ],
              "commandsCheckScripts" : false,
              "copyPaths" : [
                ".env"
              ],
              "drakkarFolderKeptLocal" : false,
              "favouriteBranches" : [
                "refs/heads/main"
              ],
              "favouriteSessions" : [
                "5f0c1d7e-0b7a-4f53-9d8e-2a1b3c4d5e6f"
              ],
              "favouritesOnly" : false,
              "hideSharedDatabaseWarning" : false,
              "languageServersAllowed" : false,
              "lastBranchType" : "fix",
              "pendingSyncPaths" : [

              ],
              "removedPresets" : [

              ],
              "root" : "file:///Users/dev/Projects/sundial/",
              "setupCommand" : "npm ci",
              "skippedCommands" : [

              ],
              "syncPaths" : [
                ".env"
              ],
              "unstarredBranches" : [

              ],
              "workspaceNames" : {
                "/Users/dev/.drakkar/worktrees/sundial-1a2b3c4d/ws-1/" : "fix noon"
              },
              "workspaceSetupAnswered" : true
            }
          ],
          "projects" : [
            {
              "group" : "Work",
              "lastOpened" : 814692800,
              "name" : "sundial",
              "root" : "file:///Users/dev/Projects/sundial/"
            },
            {
              "name" : "notes",
              "root" : "file:///Users/dev/notes/"
            },
            {
              "group" : "Work",
              "name" : "stack",
              "root" : "file:///Users/dev/Projects/stack/"
            }
          ],
          "scratch" : {
            "currentSession" : "7a6b5c4d-3e2f-4a1b-8c9d-0e1f2a3b4c5d",
            "sessions" : [
              {
                "folder" : "file:///Users/dev/Library/Application%20Support/Drakkar/Scratch/",
                "id" : "7a6b5c4d-3e2f-4a1b-8c9d-0e1f2a3b4c5d"
              }
            ]
          },
          "version" : 3,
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
                  "backlogCardWidth" : 420,
                  "mode" : "review",
                  "review" : {
                    "file" : "Sources/Clock.swift",
                    "target" : "file:///Users/dev/.drakkar/worktrees/sundial-1a2b3c4d/ws-1/"
                  },
                  "root" : "file:///Users/dev/Projects/sundial/",
                  "selectedWorkspace" : "file:///Users/dev/.drakkar/worktrees/sundial-1a2b3c4d/ws-1/",
                  "workspaces" : [
                    {
                      "path" : "file:///Users/dev/.drakkar/worktrees/sundial-1a2b3c4d/ws-1/",
                      "selectedTab" : 0,
                      "tabs" : [
                        {
                          "content" : {
                            "split" : {
                              "axis" : "sideBySide",
                              "first" : {
                                "pane" : {
                                  "directory" : "file:///Users/dev/.drakkar/worktrees/sundial-1a2b3c4d/ws-1/",
                                  "kind" : "claude",
                                  "lastActivity" : 814692900,
                                  "sessionID" : "5f0c1d7e-0b7a-4f53-9d8e-2a1b3c4d5e6f"
                                }
                              },
                              "ratio" : 0.6,
                              "second" : {
                                "pane" : {
                                  "directory" : "file:///Users/dev/.drakkar/worktrees/sundial-1a2b3c4d/ws-1/",
                                  "kind" : "shell"
                                }
                              }
                            }
                          },
                          "title" : "fix noon"
                        },
                        {
                          "content" : {
                            "pane" : {
                              "directory" : "file:///Users/dev/.drakkar/worktrees/sundial-1a2b3c4d/ws-1/",
                              "kind" : "shell"
                            }
                          },
                          "inBackground" : true
                        }
                      ]
                    },
                    {
                      "path" : "file:///Users/dev/Projects/sundial/",
                      "tabs" : [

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
              "branch" : "ws-1",
              "createdBy" : "user",
              "folder" : "file:///Users/dev/.drakkar/worktrees/stack-9f8e7d6c/ws-1/",
              "id" : "0F1E2D3C-4B5A-4978-8695-A4B3C2D1E0F1",
              "members" : [
                {
                  "base" : "main",
                  "project" : "file:///Users/dev/Projects/stack/api/",
                  "worktree" : "file:///Users/dev/.drakkar/worktrees/stack-9f8e7d6c/ws-1/api/"
                }
              ],
              "name" : "ws-1",
              "root" : "file:///Users/dev/Projects/stack/"
            }
          ]
        }
        """#

    private static let sundial = URL(filePath: "/Users/dev/Projects/sundial/", directoryHint: .isDirectory)
    private static let notes = URL(filePath: "/Users/dev/notes/", directoryHint: .isDirectory)

    /// A data folder `support` inside a temporary folder.
    private struct Support {
        let temp: TempFolder
        let folder: AppSupportFolder

        init(state: String?) throws {
            temp = try TempFolder()
            folder = AppSupportFolder(url: try temp.folder("support"))
            if let state { try temp.write(state, to: "support/state.json") }
        }

        var stateText: String {
            get throws { try String(contentsOf: folder.file("state.json"), encoding: .utf8) }
        }
    }

    @Test("Places, a project's id, its last machine, its servers' tabs and a Scratch session's machine come back")
    func placesRoundTrip() async throws {
        let support = try Support(state: nil)
        let id = ProjectID()
        let place = ProjectPlace(hostId: HostID(rawValue: "dev-1-host"), path: URL(filePath: "/home/dev/sundial/"))
        var project = Project(root: Self.sundial, projectId: id, places: [place])
        project.lastWorkspaceHost = place.hostId
        let agent = PaneState(
            kind: .claude,
            directory: URL(filePath: "/home/dev/sundial/"),
            sessionID: "a1b2",
            agentID: "pane-1",
            serverSession: "s-1"
        )
        let tabs = WorkspaceLayout(path: place.path, tabs: [TabLayout(content: .pane(agent))])
        let layout = ProjectLayout(
            root: Self.sundial,
            places: [PlaceLayout(hostId: place.hostId.rawValue, root: place.path, workspaces: [tabs])]
        )
        let state = AppState(
            projects: [project],
            windows: [WindowLayout(projects: [layout])],
            scratch: ScratchState(
                sessions: [
                    ScratchSessionRecord(
                        id: "s-1",
                        agent: .claude,
                        folder: Self.notes,
                        machine: HostID(rawValue: "dev-1-host")
                    )
                ]
            )
        )
        try await FileAppStateStore(folder: support.folder).save(state)
        let text = try support.stateText
        #expect(text.contains(#""host" : "dev-1-host""#))
        #expect(text.contains(#""path" : "/home/dev/sundial/""#))
        let loaded = try #require(try await FileAppStateStore(folder: support.folder).load())
        #expect(loaded.projects == state.projects)
        #expect(loaded.windows.first?.projects.first?.places == layout.places)
        #expect(loaded.scratch == state.scratch)
    }

    @Test("A project that lives only on a server reads with its server and writes back as it was, in format 4")
    func serverOnlyProjectRoundTrips() async throws {
        let sample = #"""
            {"version": 4, "groups": [], "windows": [], "projects": [
              {"id": "6B1F3C1E-0000-4000-8000-000000000001", "root": "file:///home/dev/srv/backend/",
               "name": "backend", "rootHost": "dev-1-host"},
              {"id": "6B1F3C1E-0000-4000-8000-000000000002", "root": "file:///Users/dev/Projects/drakkar/",
               "name": "drakkar"}]}
            """#
        let support = try Support(state: sample)
        let store = FileAppStateStore(folder: support.folder)
        let state = try #require(try await store.load())
        #expect(state.projects.map(\.rootHost) == [HostID(rawValue: "dev-1-host"), nil])
        #expect(state.projects[0].livesOnServers)
        #expect(!state.projects[1].livesOnServers)

        try await store.save(state)
        let text = try support.stateText
        #expect(text.contains(#""rootHost" : "dev-1-host""#))
        #expect(text.components(separatedBy: "rootHost").count == 2)
        #expect(try #require(try await FileAppStateStore(folder: support.folder).load()).projects == state.projects)
    }

    @Test(
        "Scratch of a file written before the machine was picked reads, its session in a tab, and writes back the same"
    )
    func scratchBeforeItsMachineRoundTrips() async throws {
        let sample = #"""
            {"version": 4, "groups": [], "windows": [], "projects": [],
             "scratch": {"currentSession": "s-2", "sessions": [
              {"id": "s-2", "folder": "file:///home/dev/.drakkar-host/scratch/", "machine": "dev-1-host"},
              {"id": "s-1", "folder": "file:///Users/dev/Library/Application%20Support/Drakkar/scratch/"}]}}
            """#
        let support = try Support(state: sample)
        let store = FileAppStateStore(folder: support.folder)
        let state = try #require(try await store.load())
        let scratch = try #require(state.scratch)
        #expect(scratch.tabs.map(\.session) == ["s-2"])
        #expect(scratch.activeTab == scratch.tabs.first?.id)
        #expect(scratch.sessions.map(\.id) == ["s-2", "s-1"])
        #expect(scratch.sessions.map(\.machine) == [HostID(rawValue: "dev-1-host"), nil])
        #expect(scratch.sessions.allSatisfy { $0.known == nil })
        #expect(scratch.lastMachine == nil)

        try await store.save(state)
        let text = try support.stateText
        #expect(!text.contains("lastMachine"))
        #expect(!text.contains("known"))
        let again = try #require(try await FileAppStateStore(folder: support.folder).load())
        #expect(again.scratch == scratch)
    }

    @Test("Scratch's last machine and what the history knew of a server's session come back")
    func scratchMachineRoundTrips() async throws {
        let support = try Support(state: nil)
        let host = HostID(rawValue: "dev-1-host")
        let known = ScratchSessionTitle(title: "Why is apt locked", date: Date(timeIntervalSince1970: 1_800_000_000))
        let state = AppState(
            scratch: ScratchState(
                sessions: [
                    ScratchSessionRecord(
                        id: "s-1",
                        agent: .claude,
                        folder: URL(filePath: "/home/dev/.drakkar-host/scratch/", directoryHint: .isDirectory),
                        machine: host,
                        known: known
                    )
                ],
                lastMachine: host
            )
        )
        try await FileAppStateStore(folder: support.folder).save(state)
        let loaded = try #require(try await FileAppStateStore(folder: support.folder).load())
        #expect(loaded.scratch == state.scratch)
        #expect(try support.stateText.contains(#""version" : 8"#))
    }

    @Test("A place that does not read loses only itself; a second place on one machine is dropped")
    func unreadablePlaces() async throws {
        let support = try Support(
            state: #"""
                {"version": 4, "groups": [], "windows": [], "projects": [{"id": "6F9619FF-8B86-4011-B42D-00C04FC964FF",
                 "root": "file:///Users/dev/Projects/sundial/", "name": "sundial", "places": [
                  {"host": "a", "path": "relative/path"}, {"host": "b", "path": "/srv/sundial/"},
                  {"host": "b", "path": "/srv/other/"}, {"path": "/srv/no-host/"}]}]}
                """#
        )
        let state = try #require(try await FileAppStateStore(folder: support.folder).load())
        let project = try #require(state.projects.first)
        #expect(project.projectId.rawValue.uuidString == "6F9619FF-8B86-4011-B42D-00C04FC964FF")
        #expect(project.places == [ProjectPlace(hostId: HostID(rawValue: "b"), path: URL(filePath: "/srv/sundial/"))])
        #expect(
            project.allPlaces(thisMac: HostID(rawValue: "mac")).map(\.hostId.rawValue) == ["mac", "b"]
        )
    }

    @Test("A file of format 3 is not read: it is set aside byte for byte and this run's save takes its place")
    func formatThreeIsSetAside() async throws {
        let support = try Support(state: Self.formatThree)
        let store = FileAppStateStore(folder: support.folder)
        #expect(try await store.load() == nil)
        let saved = AppState(projects: [Project(root: Self.sundial)])
        try await store.save(saved)
        let aside = support.folder.url.appending(path: "state.v3.old.json")
        #expect(try String(contentsOf: aside, encoding: .utf8) == Self.formatThree)
        #expect(try await FileAppStateStore(folder: support.folder).load() == saved)
        let files = FileManager.default
        #expect(try files.contentsOfDirectory(atPath: support.temp.url.path(percentEncoded: false)) == ["support"])
        #expect(
            try files.contentsOfDirectory(atPath: support.folder.url.path(percentEncoded: false)).sorted()
                == ["state.json", "state.v3.old.json"]
        )
    }
}
