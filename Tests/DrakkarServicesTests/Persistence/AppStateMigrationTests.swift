import DrakkarCore
import DrakkarModel
import Foundation
import Testing

@testable import DrakkarServices

/// `state.json` of format 3, as Drakkar before places writes it, read and written by this build: its data folder is
/// copied next to it first, each project gets the id of a project first opened at its root, and the file is written
/// back in format 4.
@Suite("App state of an older format", .hangGuard)
struct AppStateMigrationTests {
    /// A `state.json` of format 3 as Drakkar before places writes it: every part it keeps, filled.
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
    private static let stack = URL(filePath: "/Users/dev/Projects/stack/", directoryHint: .isDirectory)

    /// A data folder `support` inside a temporary folder, its copy going next to it there.
    private struct Support {
        let temp: TempFolder
        let folder: AppSupportFolder

        init(state: String? = AppStateMigrationTests.formatThree) throws {
            temp = try TempFolder()
            folder = AppSupportFolder(url: try temp.folder("support"))
            if let state { try temp.write(state, to: "support/state.json") }
        }

        var backup: URL { DataFolderBackup(folder: folder).copy(beforeFormat: 4) }

        var stateText: String {
            get throws { try String(contentsOf: folder.file("state.json"), encoding: .utf8) }
        }
    }

    @Test("A file of format 3 reads whole: the same projects, windows, tabs, preferences, groups and Scratch")
    func readsWhole() async throws {
        let support = try Support()
        let state = try #require(try await FileAppStateStore(folder: support.folder).load())
        #expect(state.version == 4)
        #expect(state.projects.map(\.root) == [Self.sundial, Self.notes, Self.stack])
        #expect(state.projects.map(\.name) == ["sundial", "notes", "stack"])
        #expect(state.projects.map(\.group) == ["Work", nil, "Work"])
        #expect(state.projects[0].lastOpened == Date(timeIntervalSinceReferenceDate: 814_692_800))
        #expect(state.projects.allSatisfy { $0.places.isEmpty })
        #expect(state.projects.map(\.projectId) == state.projects.map { ProjectID(firstOpenedAt: $0.root) })
        #expect(Set(state.projects.map(\.projectId)).count == 3)
        #expect(state.groups == [ProjectGroup(name: "Work"), ProjectGroup(name: "Empty", isCollapsed: true)])
        let window = try #require(state.windows.first)
        #expect(window.frame == WindowFrame(x: 10, y: 20, width: 1400, height: 900))
        let layout = try #require(window.projects.first)
        #expect(layout.mode == "review")
        #expect(layout.backlogCardWidth == 420)
        #expect(layout.workspaces.count == 2)
        let panes = layout.workspaces[0].tabs[0].content.panes
        #expect(panes.map(\.sessionID) == ["5f0c1d7e-0b7a-4f53-9d8e-2a1b3c4d5e6f", nil])
        #expect(layout.workspaces[0].tabs[1].inBackground == true)
        #expect(state.closedProjects.map(\.root) == [Self.notes])
        #expect(state.panels.sidebarWidth == 260)
        #expect(state.panels.dialogs["commit"] == DialogSize(width: 700, height: 500))
        #expect(state.projectPreferences.first?.setupCommand == "npm ci")
        #expect(state.projectPreferences.first?.favouriteBranches == ["refs/heads/main"])
        #expect(state.workspaceGroups.first?.members.first?.base == "main")
        #expect(state.scratch?.sessions.first?.machine == nil)
        #expect(state.scratch?.currentSession == "7a6b5c4d-3e2f-4a1b-8c9d-0e1f2a3b4c5d")
    }

    @Test("The data folder is copied whole next to it before a file of format 3 is read, and only once")
    func backsUpTheFolderOnce() async throws {
        let support = try Support()
        try support.temp.write(#"{"interfaceFontSize": 13}"#, to: "support/settings.json")
        try support.temp.write("[]", to: "support/backlog/ab12.json")
        try FileManager.default.createSymbolicLink(
            at: support.folder.file("link"),
            withDestinationURL: support.folder.file("settings.json")
        )
        let store = FileAppStateStore(folder: support.folder)
        _ = try await store.load()

        let backup = support.backup
        #expect(backup.lastPathComponent == "support backup before format 4")
        #expect(try String(contentsOf: backup.appending(path: "state.json"), encoding: .utf8) == Self.formatThree)
        #expect(try String(contentsOf: backup.appending(path: "backlog/ab12.json"), encoding: .utf8) == "[]")
        let link = try FileManager.default.destinationOfSymbolicLink(atPath: backup.appending(path: "link").path)
        #expect(link == support.folder.file("settings.json").path)

        // The copy stays the one made before the file changed.
        try await store.save(AppState(projects: [Project(root: Self.notes)]))
        _ = try await FileAppStateStore(folder: support.folder).load()
        #expect(try String(contentsOf: backup.appending(path: "state.json"), encoding: .utf8) == Self.formatThree)
        let siblings = try FileManager.default.contentsOfDirectory(atPath: support.temp.url.path)
        #expect(siblings.sorted() == ["support", "support backup before format 4"])
    }

    @Test("The copy's folders keep their permissions; a copy another process left half made is not taken for one")
    func copyKeepsPermissionsAndIgnoresAnotherCopyUnderWay() async throws {
        let support = try Support()
        let secrets = try support.temp.folder("support/secrets")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: secrets.path)
        let other = support.temp.url.appending(path: ".support backup before format 4.0F1E.partial")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        _ = try await FileAppStateStore(folder: support.folder).load()

        let copied = support.backup.appending(path: "secrets").path
        let mode = try FileManager.default.attributesOfItem(atPath: copied)[.posixPermissions] as? Int
        #expect(mode == 0o700)
        #expect(
            try String(contentsOf: support.backup.appending(path: "state.json"), encoding: .utf8) == Self.formatThree
        )
        // Its own temporary folder went; the other process's is left to it.
        let siblings = try FileManager.default.contentsOfDirectory(atPath: support.temp.url.path).sorted()
        #expect(
            siblings == [".support backup before format 4.0F1E.partial", "support", "support backup before format 4"]
        )
    }

    @Test("A file written back takes format 4 with the projects' ids, and reads back with the same ids")
    func writesFormatFour() async throws {
        let support = try Support()
        let store = FileAppStateStore(folder: support.folder)
        let state = try #require(try await store.load())
        try await store.save(state)

        let text = try support.stateText
        #expect(text.contains(#""version" : 4"#))
        #expect(text.contains(#""id" : "\#(ProjectID(firstOpenedAt: Self.sundial).rawValue.uuidString)""#))
        #expect(!text.contains(#""places""#))
        let again = try #require(try await FileAppStateStore(folder: support.folder).load())
        #expect(again.projects == state.projects)
        #expect(again.windows == state.windows)
        #expect(again.projectPreferences == state.projectPreferences)
        #expect(again.workspaceGroups == state.workspaceGroups)
        #expect(again.scratch == state.scratch)
    }

    @Test("Two readers of a file of format 3 give each project the same id before either writes")
    func sameIdForEveryReader() async throws {
        let support = try Support()
        let first = try #require(try await FileAppStateStore(folder: support.folder).load())
        let second = try #require(try await FileAppStateStore(folder: support.folder).load())
        #expect(first.projects.map(\.projectId) == second.projects.map(\.projectId))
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
                sessions: [ScratchSessionRecord(id: "s-1", folder: Self.notes, machine: HostID(rawValue: "dev-1-host"))]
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
        #expect(!FileManager.default.fileExists(atPath: support.backup.path))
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
        // Format 4 already: nothing is backed up.
        #expect(!FileManager.default.fileExists(atPath: support.backup.path))
    }

    @Test("Scratch of a file written before the machine was picked reads and writes back as it was")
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
        #expect(scratch.currentSession == "s-2")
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
                currentSession: "s-1",
                sessions: [
                    ScratchSessionRecord(
                        id: "s-1",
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
        #expect(loaded.version == 4)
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

    @Test("Without its copy, a file of format 3 stays as it is this run: nothing is written over it")
    func noCopyNoWrite() async throws {
        let support = try Support()
        // The folder the copy goes in takes nothing.
        let parent = support.temp.url.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: parent)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: parent) }

        let store = FileAppStateStore(folder: support.folder)
        let state = try #require(try await store.load())
        #expect(state.projects.count == 3)
        try await store.save(state)
        #expect(try support.stateText == Self.formatThree)
        #expect(!FileManager.default.fileExists(atPath: support.backup.path))
    }
}
