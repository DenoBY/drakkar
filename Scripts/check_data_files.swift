import Foundation

struct Exception {
    enum Rule {
        case version
        case dates
        case keys
        case mode

        var word: String? {
            switch self {
            case .version: "stamp: .implied"
            case .dates: ".secondsSince2001"
            case .keys: nil
            case .mode: "mode: nil"
            }
        }
    }

    let rule: Rule
    let reason: String
    let word: String?
    let source: String?

    private init(_ rule: Rule, _ reason: String, word: String?, source: String?) {
        self.rule = rule
        self.reason = reason
        self.word = word
        self.source = source
    }

    static func noVersion(_ reason: String, in source: String? = nil) -> Exception {
        Exception(.version, reason, word: Rule.version.word, source: source)
    }

    static func secondsSince2001(_ reason: String, in source: String? = nil) -> Exception {
        Exception(.dates, reason, word: Rule.dates.word, source: source)
    }

    static func secondsInValues(_ reason: String) -> Exception {
        Exception(.dates, reason, word: nil, source: nil)
    }

    static func systemMode(_ reason: String, in source: String? = nil) -> Exception {
        Exception(.mode, reason, word: Rule.mode.word, source: source)
    }

    static func keys(_ reason: String) -> Exception {
        Exception(.keys, reason, word: nil, source: nil)
    }
}

struct DataFile {
    let path: String
    let source: String
    let versions: String?
    let sample: String?
    let lives: String
    let reasons: [String]
    let exceptions: [Exception]

    static func versioned(
        _ path: String,
        _ source: String,
        _ versions: String,
        sample: String? = nil,
        lives: String,
        except exceptions: Exception...
    ) -> DataFile {
        DataFile(
            path: path,
            source: source,
            versions: versions,
            sample: sample ?? plain(path).joined(separator: "--"),
            lives: lives,
            reasons: exceptions.map(\.reason),
            exceptions: exceptions
        )
    }

    static func other(_ path: String, _ source: String, _ reason: String, lives: String) -> DataFile {
        DataFile(
            path: path,
            source: source,
            versions: nil,
            sample: nil,
            lives: lives,
            reasons: [reason],
            exceptions: []
        )
    }

    var name: String { path.components(separatedBy: "/").last ?? path }

    var literal: String { name.components(separatedBy: ">").last.map { $0 + "\"" } ?? name }

    private static func plain(_ path: String) -> [String] {
        path.components(separatedBy: "/").filter { !$0.contains("<") }
    }
}

let forGood = "for good"
let outlivesAutomation = "for good: an entry stays when its automation is deleted"
let oldLayout = "released without the key; the version after 1 states it"
let nonObject = "its root is no object, so it stays at version 1 and a new layout is a new file"
let handEdited = "people and agents edit it"
let ofRepository = "in the repository's folders, whose modes are its owner's"
let askedAt = "`saved_at` of AgentChangeAuthor, a type of the protocol"
let sharedType = "a type of the protocol, which the phone and other machines read"
let toolParameters = "parameters of the MCP tools"

let window: [DataFile] = [
    .versioned(
        "state.json",
        "DrakkarServices/Persistence/AppStateStore.swift",
        "FileAppStateStore.Versions",
        lives: forGood,
        except: .secondsSince2001("not taken to ISO 8601 yet"),
        .keys("`hostId`, not renamed yet")
    ),
    .versioned(
        "settings.json",
        "DrakkarServices/Settings/SettingsStore.swift",
        "FileSettingsStore.Versions",
        lives: forGood,
        except: .noVersion(oldLayout)
    ),
    .versioned(
        "last-drakkar.json",
        "DrakkarServices/Persistence/LastDrakkar.swift",
        "LastDrakkar.Versions",
        lives: forGood
    ),
    .versioned(
        "machines.json",
        "DrakkarServices/Persistence/MachineListStore.swift",
        "FileMachineList.Versions",
        lives: forGood,
        except: .keys("`hostId`: one key is not worth a version of its own")
    ),
    .versioned(
        "machines/<host>/cache.json",
        "DrakkarServices/Persistence/MachineCacheStore.swift",
        "MachineCacheFile.Versions",
        lives: "stays after Remove server",
        except: .secondsSince2001(
            "not taken to ISO 8601 yet",
            in: "DrakkarServices/Persistence/MachineCacheStore.swift"
        ),
        .keys(sharedType)
    ),
    .versioned(
        "machines/<host>/held-notes.json",
        "DrakkarServices/Persistence/MachineCacheStore.swift",
        "HeldNotesFile.Versions",
        lives: "stays after Remove server"
    ),
    .versioned(
        "machines/<host>/seen.json",
        "DrakkarServices/Persistence/MachineCacheStore.swift",
        "SeenFile.Versions",
        lives: "stays after Remove server"
    ),
    .versioned(
        "connections.json",
        "DrakkarServices/Connections/ConnectionsConfig.swift",
        "ConnectionsConfig.LiveVersions",
        lives: forGood,
        except: .keys(toolParameters)
    ),
    .versioned(
        "connections-allowed.json",
        "DrakkarServices/Connections/ConnectionsConfig.swift",
        "ConnectionsConfig.AllowedVersions",
        lives: forGood,
        except: .keys(toolParameters)
    ),
    .versioned(
        "connection-requests.json",
        "DrakkarServices/Connections/ConnectionsConfig.swift",
        "AgentRequestsVersions",
        lives: "a request until its answer",
        except: .secondsSince2001(askedAt),
        .keys(toolParameters)
    ),
    .versioned(
        "connections-moving.json",
        "DrakkarServices/Connections/ConnectionsConfig.swift",
        "ConnectionsConfig.MovingVersions",
        lives: "until the Keychain has the new names",
        except: .noVersion(nonObject)
    ),
    .versioned(
        "connections-sign-in-renames.json",
        "DrakkarServices/Connections/SignInRenameQueue.swift",
        "SignInRenameQueue.Versions",
        lives: "until every server has the new names",
        except: .noVersion(nonObject)
    ),
    .versioned(
        "connection-calls.json",
        "DrakkarServices/Connections/ConnectionServices.swift",
        "ConnectionCallJournal.Versions",
        lives: "a call with its connection",
        except: .noVersion(nonObject)
    ),
    .versioned(
        "flow-approvals.json",
        "DrakkarServices/Flows/FlowApprovals.swift",
        "FlowApprovals.Versions",
        lives: forGood
    ),
    .versioned(
        "flow-activity.json",
        "DrakkarServices/Flows/FlowActivity.swift",
        "FlowActivity.Versions",
        lives: forGood
    ),
    .versioned(
        "flow-requests.json",
        "DrakkarServices/Flows/FileFlowStore+Requests.swift",
        "FileFlowStore.RequestsVersions",
        lives: "a request until its answer",
        except: .secondsSince2001(askedAt, in: "DrakkarLocalFiles/AgentRequestsFile.swift"),
        .keys(askedAt)
    ),
    .other(
        "flow-requests.v1.json",
        "DrakkarServices/Flows/FileFlowStore+Requests.swift",
        "the copy of version 1, read for the lines nobody answered",
        lives: "until flow-requests.json has a later version"
    ),
    .versioned(
        "flows/<flow>/flow.json",
        "DrakkarModel/Flows/FlowFile.swift",
        "FileFlowStore.ManifestVersions",
        sample: "flows--flow.json",
        lives: "with the flow",
        except: .noVersion(handEdited, in: "DrakkarServices/Flows/FileFlowStore+Flows.swift"),
        .systemMode(handEdited, in: "DrakkarServices/Flows/FileFlowStore+Flows.swift")
    ),
    .versioned(
        "flow-history/<flow>/<line>/.authors.json",
        "DrakkarServices/Flows/FlowVersionAuthors.swift",
        "FlowVersionAuthors.Versions",
        sample: "flow-history--authors.json",
        lives: "with the versions it names"
    ),
    .other(
        "lsp.json",
        "DrakkarServices/LSP/LanguageServerLocator.swift",
        "people write it; Drakkar makes it empty",
        lives: forGood
    ),
    .other(
        "ssh/known_hosts",
        "DrakkarServices/Connections/ConnectionSSH.swift",
        "the format of ssh",
        lives: forGood
    ),
    .other("instance.lock", "DrakkarServices/Instance/InstanceLock.swift", "a lock with a pid", lives: forGood),
    .other(
        "automations-background.lock",
        "DrakkarServices/Automations/Background/AutomationBackgroundFiles.swift",
        "a lock",
        lives: forGood
    ),
    .other(
        "connection-calls.lock",
        "DrakkarServices/Connections/ConnectionServices.swift",
        "a lock",
        lives: forGood
    ),
    .other(
        "zsh/.zshenv",
        "DrakkarServices/Process/ShellIntegration.swift",
        "a script of zsh",
        lives: "written anew at each launch"
    ),
    .other(
        "~/Library/LaunchAgents/<label>.plist",
        "DrakkarServices/Automations/Background/AutomationLaunchAgent.swift",
        "the format of launchd",
        lives: "while automations run in the background"
    ),
    .other(
        "~/Library/Logs/Drakkar/drakkar.log",
        "DrakkarHostDarwin/DarwinLogBackend.swift",
        "a log",
        lives: "three files of 2 MB"
    ),
    .other("~/Library/Logs/Drakkar/running", "Drakkar/AppLog.swift", "one time as text", lives: "with the launch"),
]

let engine: [DataFile] = [
    .versioned(
        "project-preferences.json",
        "DrakkarHost/Storage/PreferencesStore.swift",
        "PreferencesFile.Versions",
        lives: forGood,
        except: .secondsSince2001(askedAt + "; the entries go to the other machines"),
        .keys(askedAt)
    ),
    .versioned(
        "shared-preferences/<project>.json",
        "DrakkarHost/Storage/ProjectFileStore.swift",
        "PreferencesReplicaFile.Versions",
        sample: "shared-preferences--replica.json",
        lives: forGood
    ),
    .versioned(
        "backlog/<project>.json",
        "DrakkarHost/Storage/ProjectFileStore.swift",
        "BacklogFile.Versions",
        sample: "backlog--replica.json",
        lives: forGood,
        except: .secondsInValues("the replica's values, equal on every machine and older builds")
    ),
    .versioned(
        "review-notes/<project>.json",
        "DrakkarHost/Storage/ProjectFileStore.swift",
        "ReviewNotesFile.Versions",
        sample: "review-notes--notes.json",
        lives: "until the notes are sent or deleted"
    ),
    .versioned(
        "ask-conversations/<project>.json",
        "DrakkarHost/Storage/ProjectFileStore.swift",
        "AskConversationsFile.Versions",
        sample: "ask-conversations--conversations.json",
        lives: "until the project has no conversation"
    ),
    .versioned(
        "workspace-groups.json",
        "DrakkarHost/Storage/WorkspaceGroupStore.swift",
        "WorkspaceGroupsFile.Versions",
        lives: "a group with its workspace"
    ),
    .versioned(
        "workspace-runs.json",
        "DrakkarHost/Storage/WorkspaceRunFile.swift",
        "WorkspaceRunFile.Versions",
        lives: "the last 50 workspaces",
        except: .secondsSince2001("not taken to ISO 8601 yet")
    ),
    .versioned(
        "trash-teardowns.json",
        "DrakkarHost/Storage/TrashTeardownLedger.swift",
        "TrashTeardownLedger.Versions",
        lives: "with the workspace in the trash",
        except: .noVersion(nonObject)
    ),
    .versioned(
        "notices.json",
        "DrakkarHost/Notices/NoticeBook.swift",
        "NoticeJournalFile.Versions",
        lives: "the last 1024 dismissed"
    ),
    .versioned(
        "devices.json",
        "DrakkarHost/Devices/DeviceBook.swift",
        "DeviceBookFile.Versions",
        lives: "a removed device until every server knows"
    ),
    .versioned(
        "pushes.json",
        "DrakkarHost/Pushes/PushesFile.swift",
        "PushesFile.Versions",
        lives: "with the device"
    ),
    .versioned(
        "agent-starts.json",
        "DrakkarHost/Tools/EngineChildStarts.swift",
        "EngineChildStarts.File.Versions",
        lives: "with the agent"
    ),
    .versioned(
        "session-index.json",
        "DrakkarHost/Claude/SessionIndex.swift",
        "SessionIndexFile.Versions",
        lives: "one build, a transcript 30 days",
        except: .secondsSince2001("compared for equality with a transcript's own time, to the fraction")
    ),
    .versioned(
        "places.json",
        "DrakkarHost/Places/PlaceKeeper.swift",
        "PlaceBookFile.Versions",
        lives: "with the place"
    ),
    .versioned(
        "flows-copy.json",
        "DrakkarHost/Flows/FlowsKeeper.swift",
        "FlowsKeeper.CopyFile.Versions",
        lives: "until the Mac connects",
        except: .secondsSince2001(askedAt),
        .keys(askedAt)
    ),
    .versioned(
        "flow-proposals.json",
        "DrakkarHost/Flows/FlowsKeeper.swift",
        "FlowsKeeper.ProposalsFile.Versions",
        lives: "until the Mac takes them"
    ),
    .versioned(
        "mac-settings.json",
        "DrakkarHost/Flows/FlowsKeeper.swift",
        "FlowsKeeper.SettingsFile.Versions",
        lives: "until the Mac connects",
        except: .secondsSince2001(askedAt),
        .keys(askedAt)
    ),
    .versioned(
        "moves/<move>/journal.json",
        "DrakkarHost/Move/MoveJournal.swift",
        "MoveFolders.JournalVersions",
        lives: "with the move",
        except: .noVersion(oldLayout)
    ),
    .versioned(
        "moves/<move>/sessions.json",
        "DrakkarHost/Move/SessionMover.swift",
        "SessionMover.RecordVersions",
        lives: "with the move",
        except: .noVersion(oldLayout)
    ),
    .other("moves/<move>/<part>.pack", "DrakkarHost/Move/MoveJournal.swift", "a pack of files", lives: "with the move"),
    .versioned(
        "moves/notes/<session>.json",
        "DrakkarHost/Move/MoveNotes.swift",
        "MoveNotes.NoteVersions",
        sample: "moves-notes--note.json",
        lives: "until the agent reads it",
        except: .noVersion(oldLayout)
    ),
]

let automations: [DataFile] = [
    .versioned(
        "automation-enabled.json",
        "DrakkarHost/Automations/AutomationPlaces.swift",
        "AutomationPlaces.TicksVersions",
        lives: outlivesAutomation,
        except: .keys("`ticked_at`, not renamed yet")
    ),
    .versioned(
        "automation-approvals.json",
        "DrakkarHost/Automations/AutomationPlaces.swift",
        "AutomationPlaces.ApprovalsVersions",
        lives: outlivesAutomation
    ),
    .versioned(
        "automation-schedule.json",
        "DrakkarHost/Automations/AutomationPlaces.swift",
        "AutomationPlaces.ScheduleVersions",
        lives: outlivesAutomation,
        except: .keys("`last_run`, not renamed yet")
    ),
    .versioned(
        "automation-mode.json",
        "DrakkarHost/Automations/AutomationPlaces.swift",
        "AutomationPlaces.ModeVersions",
        lives: forGood
    ),
    .versioned(
        "automation-change-requests.json",
        "DrakkarHost/Automations/AutomationPlaces.swift",
        "AgentRequestsVersions",
        lives: "a request until its answer",
        except: .secondsSince2001(askedAt),
        .keys(askedAt)
    ),
    .versioned(
        "automation-trashed.json",
        "DrakkarHost/Automations/AutomationPlaces.swift",
        "AutomationPlaces.TrashedVersions",
        lives: "the last 200 deleted"
    ),
    .versioned(
        "automation-change-notices.json",
        "DrakkarLocalFiles/SharedDataFiles.swift",
        "ChangeNoticesVersions",
        lives: outlivesAutomation
    ),
    .versioned(
        "automation-app-change-notices.json",
        "DrakkarLocalFiles/SharedDataFiles.swift",
        "AppChangeNoticesVersions",
        lives: outlivesAutomation
    ),
    .versioned(
        "automation-requests/<request>.json",
        "DrakkarHost/Automations/AutomationRequestFolder.swift",
        "AutomationRequestFolder.Versions",
        sample: "automation-requests--request.json",
        lives: "seconds, until it is taken",
        except: .noVersion(oldLayout, in: "DrakkarHost/Automations/AutomationPlaces.swift")
    ),
    .versioned(
        "automation-runs/<automation>/<run>/run.json",
        "DrakkarModel/Automations/AutomationRun.swift",
        "AutomationRunStore.RunVersions",
        lives: "the last 100 runs",
        except: .noVersion(oldLayout, in: "DrakkarHost/Automations/AutomationPlaces.swift"),
        .keys(sharedType)
    ),
    .other(
        "automation-runs/<automation>/<run>/output.log",
        "DrakkarHost/Automations/AutomationRunStore.swift",
        "what the run printed",
        lives: "with the run"
    ),
    .other(
        "automation-runs/<automation>/<run>/result.md",
        "DrakkarHost/Automations/AutomationRunStore.swift",
        "what the agent wrote",
        lives: "with the run"
    ),
    .other(
        "automation-runs/<automation>/<run>/reported",
        "DrakkarHost/Automations/AutomationRunStore.swift",
        "an empty mark",
        lives: "with the run"
    ),
    .versioned(
        "automation-run-files/<run>/start.json",
        "DrakkarHost/Automations/AutomationPlaces.swift",
        "AutomationRunStart.Versions",
        lives: "until the run ends",
        except: .noVersion(
            "one build writes and reads it",
            in: "DrakkarHost/Automations/AutomationPlaces.swift"
        ),
        .secondsSince2001("the run counts its limit from its start, to the fraction"),
        .keys(sharedType)
    ),
    .other(
        "automation-run-files/<run>/process.lock",
        "DrakkarHost/Automations/AutomationPlaces.swift",
        "a lock with a pid",
        lives: "until the run ends"
    ),
    .versioned(
        "automation-run-notices/<run>.json",
        "DrakkarHost/Automations/AutomationPlaces.swift",
        "AutomationRunNotices.Versions",
        sample: "automation-run-notices--run.json",
        lives: "until the scheduler tells of them",
        except: .noVersion(oldLayout, in: "DrakkarHost/Automations/AutomationPlaces.swift")
    ),
    .versioned(
        "automation-sessions/<agent>/idle-end.json",
        "DrakkarHost/Automations/AutomationSessions.swift",
        "IdleEndRecord.Versions",
        lives: "with the session"
    ),
    .versioned(
        "inbox/<item>.json",
        "DrakkarHost/Automations/AutomationRunStore.swift",
        "InboxFolder.ItemVersions",
        sample: "inbox--item.json",
        lives: "the last 100 in Archive",
        except: .noVersion(oldLayout, in: "DrakkarHost/Automations/AutomationPlaces.swift"),
        .keys(sharedType)
    ),
    .other("inbox/.lock", "DrakkarHost/Automations/AutomationRunStore.swift", "a lock", lives: forGood),
    .other(
        "inbox-stale-failures-swept",
        "DrakkarHost/Automations/AutomationPlaces.swift",
        "an empty mark",
        lives: forGood
    ),
    .other(
        "automations/<automation>/automation.json",
        "DrakkarModel/Automations/Automation.swift",
        "people and agents write it, and its strict reading refuses a key it does not know, `version` too",
        lives: "with the automation"
    ),
    .other(
        "automations/<automation>/PROMPT.md",
        "DrakkarModel/Automations/Automation.swift",
        "people and agents write it",
        lives: "with the automation"
    ),
    .other(
        "automations/<automation>/data/last-run.txt",
        "DrakkarHost/Automations/AutomationRunSteps.swift",
        "one time as text, for the automation's scripts",
        lives: "with the automation"
    ),
]

let server: [DataFile] = [
    .versioned(
        "machines/<machine>/devices/trusted-macs.json",
        "DrakkarHost/Devices/Server/ServerDeviceFiles.swift",
        "ServerDeviceFiles.MacVersions",
        sample: "trusted-macs.json",
        lives: "until --forget"
    ),
    .versioned(
        "machines/<machine>/devices/device-keys.json",
        "DrakkarHost/Devices/Server/ServerDeviceFiles.swift",
        "ServerDeviceFiles.KeyVersions",
        sample: "device-keys.json",
        lives: forGood
    ),
    .versioned(
        "connections/connections.json",
        "DrakkarHost/Connections/ConnectionStore.swift",
        "ConnectionStore.ConnectionsVersions",
        sample: "connections.json",
        lives: "a connection until the Mac deletes it",
        except: .keys(toolParameters)
    ),
    .versioned(
        "connections/secrets/<connection>/<secret>.json",
        "DrakkarHost/Connections/ConnectionStore.swift",
        "ConnectionStore.SecretVersions",
        sample: "secrets--secret.json",
        lives: "with the connection"
    ),
    .versioned(
        "sign-ins/<connection>.json",
        "DrakkarHost/Connections/SignInFiles.swift",
        "SignInFiles.Versions",
        sample: "sign-ins--connection.json",
        lives: "with the connection",
        except: .keys("`clientId`: one key is not worth a version of its own")
    ),
    .versioned(
        "connection-calls/calls.json",
        "DrakkarHost/Connections/ServerConnectionGateway.swift",
        "ConnectionCallJournal.Versions",
        lives: "a call with its connection",
        except: .noVersion(nonObject),
        .secondsSince2001(
            "its root is no object, so its layout stays",
            in: "DrakkarHost/Connections/ServerConnectionGateway.swift"
        )
    ),
    .other(
        "connection-calls/.lock",
        "DrakkarHost/Connections/ServerConnectionGateway.swift",
        "a lock",
        lives: forGood
    ),
    .versioned(
        "machines/<machine>/state/hooks.json",
        "DrakkarHostLinux/Daemon/HostDaemon.swift",
        "HookEndpoint.Versions",
        sample: "hooks.json",
        lives: forGood,
        except: .noVersion(oldLayout)
    ),
    .versioned(
        "secrets/claude-token.json",
        "DrakkarHost/Claude/Setup/ClaudeSetupFolders.swift",
        "ClaudeAuth.KeptTokenVersions",
        sample: "claude-token.json",
        lives: "until Sign out",
        except: .noVersion(oldLayout, in: "DrakkarHost/Agents/Setup/AgentSetupFolders.swift"),
        .secondsSince2001("a new version would leave a copy of the token beside it after Sign out")
    ),
    .versioned(
        "secrets/claude-proxy.json",
        "DrakkarHost/Agents/Setup/HostAgentProxy.swift",
        "HostAgentProxy.Versions",
        sample: "claude-proxy.json",
        lives: "until the proxy is taken away",
        except: .noVersion(oldLayout)
    ),
    .versioned(
        "<agent>/instructions.json",
        "DrakkarHost/Agents/Setup/AgentSetupFolders.swift",
        "AgentInstructionsSync.InstructionsListVersions",
        lives: forGood,
        except: .noVersion(nonObject, in: "DrakkarHost/Agents/Setup/AgentSetupFolders.swift")
    ),
    .versioned(
        "claude/settings-carried.json",
        "DrakkarHost/Claude/Setup/ClaudeSetupFolders.swift",
        "ClaudeSettingsSync.CarriedSettingsVersions",
        sample: "settings-carried.json",
        lives: forGood,
        except: .noVersion(nonObject, in: "DrakkarHost/Agents/Setup/AgentSetupFolders.swift")
    ),
    .other("host-id", "DrakkarHostLinux/Folder/HostFolder.swift", "two ids as text", lives: forGood),
    .other("host-id.lock", "DrakkarHostLinux/Folder/HostFolder.swift", "a lock", lives: forGood),
    .other("run/daemon.lock", "DrakkarHostLinux/Daemon/HostDaemon.swift", "a lock with a pid", lives: forGood),
    .other("logs/drakkar-host.log", "DrakkarHostLinux/Folder/HostFolder.swift", "a log", lives: "three files of 2 MB"),
]

let repositories: [DataFile] = [
    .versioned(
        ".drakkar/workspace/workspace.json",
        "DrakkarModel/Worktrees/WorkspaceConfig.swift",
        "WorkspaceSettingsDisk.ConfigVersions",
        sample: "workspace.json",
        lives: "with the repository",
        except: .noVersion(handEdited),
        .systemMode(ofRepository)
    ),
    .versioned(
        "<gitdir>/drakkar-parent.json",
        "DrakkarHost/Workspaces/DiskWorktreeInventory.swift",
        "DiskWorktreeInventory.LearnedParentVersions",
        lives: "with the worktree",
        except: .noVersion(oldLayout),
        .systemMode(ofRepository)
    ),
    .versioned(
        "<gitdir>/drakkar-folder.json",
        "DrakkarHost/Workspaces/WorktreeMarkers.swift",
        "WorktreeMarkers.CopiedFolderNoteVersions",
        lives: "with the worktree",
        except: .noVersion(oldLayout),
        .systemMode(ofRepository)
    ),
    .versioned(
        "<gitdir>/root-copies.json",
        "DrakkarHost/Workspaces/RootFiles.swift",
        "RootCopyNotes.RecordVersions",
        lives: "with the worktree",
        except: .noVersion(oldLayout),
        .systemMode(ofRepository)
    ),
    .versioned(
        "<workspaces>/.drakkar-workspace-numbers.json",
        "DrakkarHost/Workspaces/WorkspaceNumbers.swift",
        "WorkspaceNumbers.Versions",
        lives: "with the folder of workspaces"
    ),
    .other(
        "<gitdir>/drakkar.json",
        "DrakkarModel/Worktrees/DrakkarWorktreeMarker.swift",
        "a type of the protocol with its own `version`; a shell hook writes it too",
        lives: "with the worktree"
    ),
    .other(
        "<gitdir>/drakkar-agent-files/state.json",
        "DrakkarModel/Worktrees/AgentFiles.swift",
        "its own `version`; a shell hook writes it too",
        lives: "with the worktree"
    ),
    .other(
        "<gitdir>/drakkar-agent-files.lock",
        "DrakkarHost/Workspaces/AgentFilesSync.swift",
        "a lock",
        lives: "with the worktree"
    ),
    .other(
        "<gitdir>/drakkar-trashed",
        "DrakkarModel/Worktrees/TrashedWorktree.swift",
        "one path as text",
        lives: "while the worktree is in the trash"
    ),
    .other(
        "<workspaces>/.trash/<entry>.json",
        "DrakkarModel/Worktrees/TrashedWorktree.swift",
        "a type of the protocol with its own `version`",
        lives: "until the purge, ten minutes"
    ),
    .other(
        "<workspaces>/.metadata_never_index",
        "DrakkarHost/Workspaces/DiskWorkspaceMaker.swift",
        "an empty mark of Spotlight",
        lives: forGood
    ),
]

let registry = window + engine + automations + server + repositories

let otherProgramsNames: Set<String> = [
    ".credentials.json", ".luarc.json", "agent-registry.json", "assistant-daemon-state.json", "auth.json",
    "buildServer.json", "claude-hooks-clean.json", "claude-hooks.json", "claude-mcp.json", "codex-package.json",
    "codex-thread.json", "compile_commands.json", "composer.json", "hook.json", "jsconfig.json", "manifest.json",
    "mcp.json", "package-lock.json", "package.json", "plugin.json", "reminder.json", "scheduled_tasks.json",
    "settings.local.json", "tsconfig.json",
]
let otherProgramsElements = ["DrakkarHost/Claude/ClaudeCopyProbe.swift": "a session of Claude Code, named by its pid"]

let otherWriters: [String: String] = [
    "DrakkarHost/Agents/Setup/AgentInstaller.swift": "locks of an install",
    "DrakkarHost/Agents/Setup/AgentInstructionsSync.swift": "the user's instructions on a server",
    "DrakkarHost/Agents/ShellShim.swift": "shims of the agents' commands",
    "DrakkarHost/Automations/AutomationRunner.swift": "the mark of a sweep",
    "DrakkarHost/Automations/FileAutomationStore+Move.swift": "an automation moved from another machine",
    "DrakkarHost/Automations/FileAutomationStore.swift": "an automation's own files",
    "DrakkarHost/Claude/AgentFiles/ClaudeAgentSupport.swift": "files for Claude Code",
    "DrakkarHost/Claude/AgentFiles/ClaudeShim.swift": "files for Claude Code",
    "DrakkarHost/Claude/AgentFiles/HookSettings.swift": "files for Claude Code",
    "DrakkarHost/Claude/AgentFiles/MCPConfig.swift": "files for Claude Code",
    "DrakkarHost/Claude/AgentFiles/StatusLineScript.swift": "files for Claude Code",
    "DrakkarHost/Claude/AgentFiles/WorktreeHooks.swift": "files for Claude Code",
    "DrakkarHost/Claude/Setup/ClaudeSettingsSync.swift": "Claude Code's settings on a server",
    "DrakkarHost/Codex/AgentFiles/CodexAgentSupport.swift": "files for Codex",
    "DrakkarHost/Codex/Headless/CodexHeadlessRunner.swift": "files of one run",
    "DrakkarHost/Codex/Headless/CodexRunFiles.swift": "files of one run",
    "DrakkarHost/Codex/PendingAsks/CodexPendingAsks.swift": "a request to a tab of Codex",
    "DrakkarHost/Codex/Setup/CodexSetup.swift": "Codex's first settings on a server",
    "DrakkarHost/Connections/HostCurl.swift": "files of one call",
    "DrakkarHost/Connections/ServerAutomationConnections.swift": "files of one run",
    "DrakkarHost/Files/DiskFiles.swift": "the project's files",
    "DrakkarHost/Flows/FlowPluginBuilder.swift": "the plugin of a flow, built again from it",
    "DrakkarHost/Git/CLIGitClient.swift": "input of one git command",
    "DrakkarHost/Git/IndexCopy.swift": "input of one git command",
    "DrakkarHost/Git/WorkTreeFile.swift": "the project's files",
    "DrakkarHost/LSP/LanguageServerIndexes.swift": "whose index a folder of cache/lsp is",
    "DrakkarHost/Log/RotatingLogFile.swift": "the logs",
    "DrakkarHost/Log/RunMarker.swift": "the mark of a run in the logs",
    "DrakkarHost/Move/MovePack.swift": "the packs of a move",
    "DrakkarHost/Move/WorkspaceMover+Target.swift": "the packs of a move and the project's files",
    "DrakkarHost/Platform/FileTreeCopy.swift": "the project's files",
    "DrakkarHost/Storage/StoredFile.swift": "writes for others",
    "DrakkarHost/Terminal/PastedFiles.swift": "files pasted for agents, 30 days",
    "DrakkarHost/Workspaces/AgentFileTree.swift": "the agents' files of a workspace",
    "DrakkarHost/Workspaces/InfoExclude.swift": "ignore files of git",
    "DrakkarHost/Workspaces/WorktreeTrash.swift": "the records of the trash",
    "DrakkarHostLinux/Daemon/DaemonLauncher.swift": "the unit of systemd",
    "DrakkarHostLinux/Daemon/VersionCleanup.swift": "marks of the builds in use, 24 hours",
    "DrakkarHostLinux/Folder/FreedesktopTrash.swift": "the trash of the desktop",
    "DrakkarHostLinux/Process/SpawnRunner.swift": "a script of one run",
    "DrakkarLocalFiles/AtomicFile.swift": "writes for others",
    "DrakkarLocalFiles/AutomationSSHCommand+Write.swift": "files of one run",
    "DrakkarLocalFiles/Claude/ClaudeRunFiles.swift": "files of one run",
    "DrakkarLocalFiles/Connections/SignInLocks.swift": "locks of the sign-ins",
    "DrakkarLocalFiles/SSHLocalCopy.swift": "a file copied from a server for the user",
    "DrakkarLocalFiles/VersionedFile.swift": "writes for others",
    "DrakkarRemote/Askpass/AskpassServer.swift": "a script of one connection",
    "DrakkarServices/Files/TemporaryVideos.swift": "a copy the player reads",
    "DrakkarServices/Flows/FileFlowStore+Files.swift": "the flows' own files",
    "DrakkarServices/Flows/FileFlowStore+OldFlows.swift": "the flows' own files",
    "DrakkarServices/Flows/FileFlowStore+Sharing.swift": "the flows' own files",
    "DrakkarServices/Flows/FlowHistory.swift": "the last 20 versions of a flow's file",
    "DrakkarServices/Flows/FlowLayout.swift": "the flows' own files",
    "DrakkarServices/Flows/FlowLineFolder.swift": "the flows' own files",
    "DrakkarServices/LSP/LanguageServerScanner.swift": "an empty lsp.json",
    "DrakkarServices/Persistence/AppSupportFolder.swift": "writes for others",
    "DrakkarServices/Process/SystemProcessRunner.swift": "input and output of one program",
    "DrakkarTerminal/TerminalApp.swift": "ghostty's settings of one launch",
]

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

func swiftFiles(in folder: String) -> [URL] {
    let files = FileManager.default.enumerator(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil)
    return (files?.allObjects ?? []).compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
}

func path(of file: URL, in folder: String) -> String {
    String(file.path.dropFirst(root.appendingPathComponent(folder).path.count + 1))
}

func code(of file: URL) -> String {
    ((try? String(contentsOf: file, encoding: .utf8)) ?? "")
        .components(separatedBy: "\n")
        .filter { !$0.drop { $0 == " " }.hasPrefix("//") }
        .joined(separator: "\n")
}

func matches(_ pattern: String, in text: String) -> [String] {
    let regex = try! NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
    return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
        Range(match.range(at: match.numberOfRanges - 1), in: text).map { String(text[$0]) }
    }
}

func versions(in source: String) -> [String] {
    guard source.contains(": Int, DataFileVersions") else { return [] }
    var outer: [(indent: Int, name: String)] = []
    var found: [String] = []
    for line in source.components(separatedBy: "\n") {
        guard
            let name = matches(
                #"^ *(?:(?:public|private|fileprivate|package|final|indirect|nonisolated) )*"#
                    + #"(?:struct|enum|class|actor|extension|protocol) ([\w.]+)"#,
                in: line
            ).first
        else { continue }
        let indent = line.prefix { $0 == " " }.count
        outer.removeAll { $0.indent >= indent }
        outer.append((indent, name))
        if line.contains(": Int, DataFileVersions") { found.append(outer.map(\.name).joined(separator: ".")) }
    }
    return found
}

func jsonNames(in source: String) -> Set<String> {
    guard source.contains(".json\"") else { return [] }
    return Set(
        matches(#""([^"\s]*\.json)""#, in: source).compactMap { literal in
            let name = literal.components(separatedBy: "/").last ?? literal
            if name == ".json" { return nil }
            return name.contains("\\(") ? ">.json" : name
        }
    )
}

let sources = Dictionary(
    uniqueKeysWithValues: swiftFiles(in: "Sources")
        .map { (path(of: $0, in: "Sources"), $0) }
        .filter { !$0.0.hasPrefix("Drakkar/Debug/") && !$0.0.hasPrefix("DrakkarUI/") }
        .map { ($0.0, code(of: $0.1)) }
)
let homes = sources.reduce(into: [String: [String]]()) { homes, source in
    for name in versions(in: source.value) { homes[name, default: []].append(source.key) }
}
let tests = swiftFiles(in: "Tests").filter { $0.lastPathComponent.hasSuffix("DataFileSamplesTests.swift") }
    .map(code).joined(separator: "\n")
let fixtures = Set(
    ((FileManager.default.enumerator(atPath: root.appendingPathComponent("Tests").path)?.allObjects ?? []) as? [String]
        ?? [])
        .compactMap { matches(#"/Fixtures/DataFiles/v[^/]+/([^/]+\.json)$"#, in: $0).first }
)

var problems: [String] = []

for file in registry {
    if !(sources[file.source] ?? "").contains(file.literal) {
        problems.append("\(file.path) is not named in Sources/\(file.source): correct its line or take it out")
    }
    if (file.reasons + [file.lives]).contains(where: \.isEmpty) {
        problems.append("\(file.path) has no reason or no life: write them")
    }
    if let versions = file.versions, homes[versions]?.count != 1 {
        problems.append("\(file.path) has no one \(versions) in Sources: correct its line or take it out")
    }
    if let sample = file.sample {
        if !fixtures.contains(sample) {
            problems.append("\(file.path) has no sample \(sample) in Tests/*/Fixtures/DataFiles/v<X.Y.Z>/")
        }
        if matches(#"("(?:[^"]*/)?"# + NSRegularExpression.escapedPattern(for: sample) + "\")", in: tests).isEmpty {
            problems.append("\(file.path) has no line in HostDataFileSamplesTests or AppDataFileSamplesTests")
        }
    }
}

let names = Set(registry.map(\.name).filter { !$0.contains("<") })
let elementSources = Set(registry.filter { $0.name.contains(">") }.map(\.source)).union(otherProgramsElements.keys)
let samples = Set(registry.compactMap(\.sample) + names)
var spelled: Set<String> = []
for (source, text) in sources {
    for name in jsonNames(in: text) {
        spelled.insert(name)
        let isKnown =
            name == ">.json" ? elementSources.contains(source) : names.union(otherProgramsNames).contains(name)
        if !isKnown { problems.append("Sources/\(source) names \(name), which is not in the registry") }
    }
}
for name in otherProgramsNames.subtracting(spelled) {
    problems.append("\(name) of another program is not named in Sources: take it out of otherProgramsNames")
}
for (name, sources) in homes where !registry.contains(where: { $0.versions == name }) {
    problems.append("Sources/\(sources.joined(separator: ", ")): the file of \(name) is not in the registry")
}
for sample in fixtures.subtracting(samples) {
    problems.append("The sample \(sample) in Tests/*/Fixtures/DataFiles is of no file of the registry")
}

for row in tests.components(separatedBy: ".of(").dropFirst() {
    let sample = row.components(separatedBy: "\"").dropFirst().first ?? ""
    let excused = registry.filter { $0.sample == sample }.flatMap(\.exceptions).map(\.rule)
    let old = matches(#"\.excusing\(([^)]*)\)"#, in: row).first ?? ""
    let excuses: [(String, Exception.Rule)] = [
        (".snakeOrIdKeys", .keys), (".secondsSince2001", .dates), (".systemMode", .mode),
    ]
    for (word, rule) in excuses
    where old.contains(word) && !excused.contains(rule) {
        problems.append("The test of \(sample) excuses \(word), which the registry gives no reason for")
    }
}

let exceptions = registry.flatMap { file in
    file.exceptions.compactMap { exception in
        exception.word.map {
            (word: $0, source: exception.source ?? homes[file.versions ?? ""]?.first ?? file.source)
        }
    }
}
func says(_ word: String, ofDataFile source: String) -> Bool {
    word != Exception.Rule.mode.word || source.contains("VersionedFile(")
}
let ownWords: Set<String> = ["DrakkarLocalFiles/VersionedFile.swift"]
for word in Set(exceptions.map(\.word)) {
    let allowed = Set(exceptions.filter { $0.word == word }.map(\.source))
    let used = Set(sources.filter { $0.value.contains(word) && says(word, ofDataFile: $0.value) }.keys)
        .subtracting(ownWords)
    for source in used.subtracting(allowed) {
        problems.append("Sources/\(source) says `\(word)`, which no file of the registry has a reason for there")
    }
    for source in allowed.subtracting(used) {
        problems.append("Sources/\(source) no longer says `\(word)`: take the exception out of the registry")
    }
}

let writes =
    #"(\b(?:AtomicFile|StoredFile|WholeFile|AutomationDisk|AgentFileFailure)\.write\(|\breplaceFile\("#
    + #"|\.write\(to:|\bO_CREAT\b|\bcreateFile\(atPath)"#
let writers = Set(sources.filter { !matches(writes, in: $0.value).isEmpty }.keys)
let ownWriters = Set(registry.map(\.source) + homes.values.flatMap(\.self))
for source in writers.subtracting(ownWriters).subtracting(otherWriters.keys) {
    problems.append("Sources/\(source) writes a file of no line of the registry")
}
for source in Set(otherWriters.keys).subtracting(writers) {
    problems.append("Sources/\(source) writes no file: take it out of otherWriters")
}

for problem in problems.sorted() {
    FileHandle.standardError.write(Data("✘ \(problem)\n".utf8))
}
exit(problems.isEmpty ? 0 : 1)
