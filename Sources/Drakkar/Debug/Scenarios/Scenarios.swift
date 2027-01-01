#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// The end-to-end scenarios by name: `DRAKKAR_SCENARIO=<name>`, `Scripts/scenarios.sh <name>`.
///
/// A new scenario is a file in this folder with a ``Scenario`` and one line here.
enum Scenarios {
    static let catalog = ScenarioCatalog<Scenario>([
        ("workspace", WorkspaceScenario.scenario),
        ("split-close", SplitCloseScenario.scenario),
        ("branch-switch", BranchSwitchScenario.scenario),
        ("checkout-revision", CheckoutRevisionScenario.scenario),
        ("merge-in-progress", MergeInProgressScenario.scenario),
        ("git-log-filters", GitLogFiltersScenario.scenario),
        ("git-log-details", GitLogDetailsScenario.scenario),
        ("git-log-fetch", GitLogFetchScenario.scenario),
        ("git-log-hide-branches", GitLogHideBranchesScenario.scenario),
        ("branch-merge-rebase", BranchMergeRebaseScenario.scenario),
        ("git-log-merge-files", GitLogMergeFilesScenario.scenario),
        ("git-log-cherry-pick", GitLogCherryPickScenario.scenario),
        ("git-log-branch-delete", GitLogBranchDeleteScenario.scenario),
        ("git-log-branch-rename", GitLogBranchRenameScenario.scenario),
        ("interface-scale", InterfaceScaleScenario.scenario),
        ("rebase-in-progress", RebaseInProgressScenario.scenario),
        ("review-in-window", ReviewInWindowScenario.scenario),
        ("changes-and-ask", ChangesAndAskScenario.scenario),
        ("review-rollback", ReviewRollbackScenario.scenario),
        ("review-swap", ReviewSwapScenario.scenario),
        ("review-wide-line", ReviewWideLineScenario.scenario),
        ("review-image", ReviewImageScenario.scenario),
        ("git-log-image", GitLogImageScenario.scenario),
        ("review-fold-steps", ReviewFoldStepsScenario.scenario),
        ("merge-wide-line", MergeWideLineScenario.scenario),
        ("merge-resolve-simple", MergeResolveSimpleScenario.scenario),
        ("merge-fold-steps", MergeFoldStepsScenario.scenario),
        ("merge-insertion-scroll", MergeInsertionScrollScenario.scenario),
        ("review-notes-kept", ReviewNotesKeptScenario.scenario),
        ("review-send", ReviewSendScenario.scenario),
        ("ask-about-code", AskAboutCodeScenario.scenario),
        ("ask-waiting", AskWaitingScenario.scenario),
        ("review-definition", ReviewDefinitionScenario.scenario),
        ("review-group-definition", ReviewGroupDefinitionScenario.scenario),
        ("review-find", ReviewFindScenario.scenario),
        ("agent-files", AgentFilesScenario.scenario),
        ("tabs", TabsScenario.scenario),
        ("new-tab-place", NewTabPlaceScenario.scenario),
        ("codex-tab", CodexTabScenario.scenario),
        ("codex-flow", CodexFlowScenario.scenario),
        ("codex-trust", CodexTrustScenario.scenario),
        ("codex-sessions", CodexSessionsScenario.scenario),
        ("second-agent", SecondAgentScenario.scenario),
        ("codex-automations", CodexAutomationsScenario.scenario),
        ("agent-unready", AgentUnreadyScenario.scenario),
        ("project-switch-focus", ProjectSwitchFocusScenario.scenario),
        ("flow-sets", FlowSetsScenario.scenario),
        ("flow-sessions", FlowSessionsScenario.scenario),
        ("inbox", InboxScenario.scenario),
        ("connections-settings", ConnectionsSettingsScenario.scenario),
        ("connections-oauth", ConnectionsOAuthScenario.scenario),
        ("settings-menu-click", SettingsMenuClickScenario.scenario),
        ("automations-settings", AutomationsSettingsScenario.scenario),
        ("automation-command-sandbox", AutomationCommandSandboxScenario.scenario),
        ("second-launch", SecondLaunchScenario.scenario),
        ("welcome-recent", WelcomeRecentScenario.scenario),
        ("files-editor", FilesEditorScenario.scenario),
        ("files-editorconfig", FilesEditorConfigScenario.scenario),
        ("files-rename-references", FilesRenameReferencesScenario.scenario),
        ("files-completion", FilesCompletionScenario.scenario),
        ("files-wide-line", FilesWideLineScenario.scenario),
        ("files-gutter", FilesGutterScenario.scenario),
        ("scrollers", ScrollersScenario.scenario),
        ("markdown-scroller", MarkdownScrollerScenario.scenario),
        ("files-image-viewer", FilesImageViewerScenario.scenario),
        ("files-csv-table", FilesCSVTableScenario.scenario),
        ("files-spreadsheet", FilesSpreadsheetScenario.scenario),
        ("files-video", FilesVideoScenario.scenario),
        ("files-compare", FilesCompareScenario.scenario),
        ("find-toggle-keys", FindToggleKeysScenario.scenario),
        ("excluded-folders", ExcludedFoldersScenario.scenario),
        ("files-git-ignore", FilesGitIgnoreScenario.scenario),
        ("find-in-files", FindInFilesScenario.scenario),
        ("sessions", SessionsScenario.scenario),
        ("sessions-sdk", SessionsSDKScenario.scenario),
        ("settings", SettingsScenario.scenario),
        ("proxy-settings", ProxySettingsScenario.scenario),
        ("settings-devices", SettingsDevicesScenario.scenario),
        ("keymap-search", KeymapSearchScenario.scenario),
        ("agent-copies", AgentCopiesScenario.scenario),
        ("tab-rows", TabRowsScenario.scenario),
        ("status-bar-usage", StatusBarUsageScenario.scenario),
        ("language-server", LanguageServerScenario.scenario),
        ("workspace-settings", WorkspaceSettingsScenario.scenario),
        ("notice-history", NoticeHistoryScenario.scenario),
        ("merge-tool", MergeToolScenario.scenario),
        ("agent-status", AgentStatusScenario.scenario),
        ("answer-elsewhere", AnswerElsewhereScenario.scenario),
        ("answer-elsewhere-codex", AnswerElsewhereCodexScenario.scenario),
        ("terminal-control", TerminalControlScenario.scenario),
        ("begin-elsewhere", BeginElsewhereScenario.scenario),
        ("open-tabs-elsewhere", OpenTabsElsewhereScenario.scenario),
        ("setup-elsewhere", SetupElsewhereScenario.scenario),
        ("agent-waits-workspaces", WorkspaceWaitScenario.scenario),
        ("report-after-clear", ReportAfterClearScenario.scenario),
        ("tools-notice", ToolsNoticeScenario.scenario),
        ("agent-requests", AgentRequestsScenario.scenario),
        ("connection-call", ConnectionCallScenario.scenario),
        ("connection-proxy", ConnectionProxyScenario.scenario),
        ("edit-scope", EditScopeScenario.scenario),
        ("push-many", PushManyScenario.scenario),
        ("update-project", UpdateProjectScenario.scenario),
        ("commit", CommitScenario.scenario),
        ("commit-nothing", CommitNothingScenario.scenario),
        ("dialog-resize", DialogResizeScenario.scenario),
        ("merge-many", MergeManyScenario.scenario),
        ("merge-tool-conflict", MergeToolConflictScenario.scenario),
        ("quit-busy", QuitBusyScenario.scenario),
        ("updates", UpdatesScenario.scenario),
        ("update-required", UpdateRequiredScenario.scenario),
        ("teardown-at-purge", TeardownAtPurgeScenario.scenario),
        ("project-trash", ProjectTrashScenario.scenario),
        ("project-picker-open-folder", ProjectPickerOpenFolderScenario.scenario),
        ("setup-skip", SetupSkipScenario.scenario),
        ("setup-stop", SetupStopScenario.scenario),
        ("full-setup", FullSetupScenario.scenario),
        ("new-workspace-links", NewWorkspaceLinksScenario.scenario),
        ("merged-child-agent-files", MergedChildScenario.scenario),
        ("merge-safety", MergeSafetyScenario.scenario),
        ("resolve-myself", ResolveMyselfScenario.scenario),
        ("conflict-choices", ConflictChoicesScenario.scenario),
        ("terminal-find", TerminalFindScenario.scenario),
        ("git-init-outside", GitInitOutsideScenario.scenario),
        ("multi-repo", MultiRepoScenario.scenario),
        ("multi-repo-mcp", MultiRepoMCPScenario.scenario),
        ("multi-repo-git", MultiRepoGitScenario.scenario),
        ("multi-repo-workspace", MultiRepoWorkspaceScenario.scenario),
        ("multi-repo-left-behind", MultiRepoLeftBehindScenario.scenario),
        ("workspace-name-reuse", WorkspaceNameReuseScenario.scenario),
        ("workspace-numbers", WorkspaceNumbersScenario.scenario),
        ("workspace-numbers-group-undo", WorkspaceNumbersScenario.groupUndo),
        ("delete-dialog-icons", DeleteDialogIconsScenario.scenario),
        ("delete-unsaved-files", DeleteUnsavedFilesScenario.scenario),
        ("backlog", BacklogScenario.scenario),
        ("backlog-notices", BacklogNoticesScenario.scenario),
        ("backlog-resize", BacklogResizeScenario.scenario),
        ("mode-rail", ModeRailScenario.scenario),
        ("notifications", NotificationsScenario.scenario),
        ("scratch", ScratchScenario.scenario),
        ("scratch-tabs", ScratchTabsScenario.scenario),
        ("server-connect", ServerConnectScenario.scenario),
        ("server-place", ServerPlaceScenario.scenario),
        ("server-tab-switch", ServerTabSwitchScenario.scenario),
        ("new-tab-machines", NewTabMachinesScenario.scenario),
        ("server-paste", ServerPasteScenario.scenario),
        ("server-link", ServerLinkScenario.scenario),
        ("server-open-folder", ServerOpenFolderScenario.scenario),
        ("server-place-dialogs", ServerPlaceDialogsScenario.scenario),
        ("server-update-project", ServerUpdateProjectScenario.scenario),
        ("workspace-settings-machines", WorkspaceSettingsMachinesScenario.scenario),
        ("workspace-settings-shared-ask", WorkspaceSettingsSharedAskScenario.scenario),
        ("workspace-settings-own-files", WorkspaceSettingsOwnFilesScenario.scenario),
        ("workspace-settings-ignore-machines", WorkspaceSettingsIgnoreMachinesScenario.scenario),
        ("server-move", ServerMoveScenario.scenario),
        ("workspace-move", WorkspaceMoveScenario.scenario),
        ("server-codex", ServerCodexScenario.scenario),
        ("server-scratch", ServerScratchScenario.scenario),
        ("server-offline", ServerOfflineScenario.scenario),
        ("server-review-send", ServerReviewSendScenario.scenario),
        ("server-reinstalled", ServerReinstalledScenario.scenario),
        ("server-remove-shared", ServerRemoveSharedScenario.scenario),
        ("server-connections-sync", ServerConnectionsSyncScenario.scenario),
        ("server-connection-call", ServerConnectionCallScenario.scenario),
        ("server-backlog-sync", ServerBacklogSyncScenario.scenario),
        ("server-send-files", ServerSendFilesScenario.scenario),
        ("server-inbox", ServerInboxScenario.scenario),
        ("server-automations", ServerAutomationsScenario.scenario),
    ])

    /// Code no scenario can reach, held by unit tests: a changed file here calls for no scenario.
    static let unitTested = ScenarioPaths(
        // Scenarios play the updates (``PlayedUpdater``); DrakkarTests call it as Sparkle does.
        "Sources/Drakkar/SparkleUpdater.swift"
    )

    static let alwaysInQuickRun: Set<String> = [
        "workspace", "tabs", "files-editor", "review-in-window", "review-send", "ask-about-code", "commit",
        "merge-tool", "delete-unsaved-files", "second-launch",
    ]

    /// Code every scenario goes through: a change here runs them all on `--changed`.
    static let shared = ScenarioPaths(
        "Package.swift",
        "Scripts/scenarios.sh",
        "Scripts/package_app.sh",
        "Scripts/scenario_windows.swift",
        "Scripts/fake-claude.sh",
        "Sources/DrakkarCore/Scenarios/",
        "Sources/Drakkar/main.swift",
        "Sources/Drakkar/AppDelegate.swift",
        "Sources/Drakkar/AppBuild.swift",
        "Sources/Drakkar/SettingsFollowers.swift",
        "Sources/Drakkar/StoreAssembly.swift",
        "Sources/Drakkar/AgentParts.swift",
        "Sources/Drakkar/Claude/",
        "Sources/Drakkar/SupportFolderHold.swift",
        "Sources/Drakkar/ThisMacEngine.swift",
        "Sources/Drakkar/LaunchEnvironment.swift",
        // The handshake with this Mac's host, which every launch goes through.
        "Sources/DrakkarHost/HostEngine.swift",
        "Sources/DrakkarProtocol/Transport/FrameConnection.swift",
        "Sources/DrakkarProtocol/Client/HostClient.swift",
        "Sources/DrakkarProtocol/RPC/Handshake.swift",
        "Sources/DrakkarModel/Project/ProjectPlace.swift",
        "Sources/DrakkarModel/Project/ProjectID.swift",
        "Sources/DrakkarState/Machines/",
        "Sources/Drakkar/MainMenu.swift",
        "Sources/Drakkar/Debug/Harnesses.swift",
        "Sources/Drakkar/Debug/Scenarios/AccessibilityProbes.swift",
        "Sources/Drakkar/Debug/Scenarios/FilesProbes.swift",
        "Sources/Drakkar/Debug/Scenarios/GitProbes.swift",
        "Sources/Drakkar/Debug/Scenarios/Probes.swift",
        "Sources/Drakkar/Debug/Scenarios/ScenarioChildren.swift",
        "Sources/Drakkar/Debug/Scenarios/ScenarioContext.swift",
        "Sources/Drakkar/Debug/Scenarios/ScenarioInstance.swift",
        "Sources/Drakkar/Debug/Scenarios/ScenarioRecorder.swift",
        "Sources/Drakkar/Debug/Scenarios/ScenarioRun.swift",
        "Sources/Drakkar/Debug/Scenarios/ScenarioWindowLevels.swift",
        "Sources/Drakkar/Debug/Scenarios/Scenarios.swift",
        "Sources/Drakkar/Debug/Scenarios/TabProbes.swift",
        "Sources/Drakkar/Debug/Scenarios/UserInput.swift",
        "Sources/DrakkarUI/Theme/",
        "Sources/DrakkarUI/App/AppScreens.swift",
        "Sources/DrakkarState/App/AppScreensApp.swift",
        "Sources/DrakkarUI/App/AppChrome.swift",
        "Sources/DrakkarUI/App/BundledFonts.swift",
        "Sources/DrakkarUI/App/Keymap.swift",
        "Sources/DrakkarState/App/Observe.swift",
        "Sources/DrakkarUI/Components/Surface.swift",
        "Sources/DrakkarUI/Components/Metrics.swift",
        "Sources/DrakkarUI/Components/Icon.swift",
        "Sources/DrakkarUI/Components/SVGPath.swift",
        "Sources/DrakkarUI/Components/TitleBarDoubleClick.swift",
        "Sources/DrakkarUI/Components/ShortcutKey.swift",
        "Sources/DrakkarUI/Components/OverlayHost.swift",
        "Sources/DrakkarUI/Components/OverlayKeyRoute.swift",
        "Sources/DrakkarUI/Components/ChromeButton.swift",
        "Sources/DrakkarUI/Components/ChromeScrollView.swift",
        "Sources/DrakkarUI/Components/StatusDot.swift",
        "Sources/DrakkarUI/Components/TabScroller.swift",
        "Sources/DrakkarUI/Components/DividerHandle.swift",
        "Sources/DrakkarUI/Components/Controls.swift",
        "Sources/DrakkarUI/Components/SegmentCell.swift",
        "Sources/DrakkarUI/Components/FieldSurface.swift",
        "Sources/DrakkarUI/Window/WindowCoordinator.swift",
        "Sources/DrakkarUI/Window/WindowMaker.swift",
        "Sources/DrakkarState/App/WindowCoordinatorApp.swift",
        "Sources/DrakkarUI/Window/WindowHooks.swift",
        "Sources/DrakkarUI/Window/WindowParts.swift",
        "Sources/DrakkarUI/Window/WindowActions.swift",
        "Sources/DrakkarUI/Window/ProjectWindowController.swift",
        "Sources/DrakkarUI/Window/ProjectView.swift",
        "Sources/DrakkarUI/Window/TitleBarView.swift",
        "Sources/DrakkarUI/Window/BranchButton.swift",
        "Sources/DrakkarUI/Window/BranchMenu.swift",
        "Sources/DrakkarUI/Window/NotificationsBell.swift",
        "Sources/DrakkarUI/Window/ProjectTabButton.swift",
        "Sources/DrakkarUI/Window/PanelLimits.swift",
        "Sources/DrakkarUI/Sidebar/ModeRail.swift",
        "Sources/DrakkarUI/Sidebar/SidebarView.swift",
        "Sources/DrakkarUI/Workspaces/WorkspacesSidebar.swift",
        "Sources/DrakkarUI/Workspaces/SidebarParts.swift",
        "Sources/DrakkarUI/Workspaces/WorkspacesSidebar+Menus.swift",
        "Sources/DrakkarUI/Workspaces/WorkspaceRows.swift",
        "Sources/DrakkarUI/Tabs/WorkspacesArea.swift",
        "Sources/DrakkarUI/Tabs/TabStripView.swift",
        "Sources/DrakkarUI/Tabs/TabStripRow.swift",
        "Sources/DrakkarUI/Tabs/TabStripButton.swift",
        "Sources/DrakkarUI/Tabs/TerminalPool.swift",
        "Sources/DrakkarState/Agents/PaneForegrounds.swift",
        "Sources/DrakkarState/Agents/PaneTerminalsApp.swift",
        "Sources/DrakkarState/AppStore.swift",
        "Sources/DrakkarState/App/AppWindows.swift",
        "Sources/DrakkarState/StoreServices.swift",
        "Sources/DrakkarState/Project/RepositoryState.swift",
        "Sources/DrakkarState/Project/View/WorkMode.swift",
        "Sources/DrakkarState/Project/View/ProjectViewState.swift",
        "Sources/DrakkarState/Project/View/RenameTarget.swift",
        "Sources/DrakkarState/Project/Creation/NewWorkspaceRequest.swift",
        "Sources/DrakkarState/Project/Creation/PendingWorkspace.swift",
        "Sources/DrakkarState/Project/Creation/WorkspaceCreationFailure.swift",
        "Sources/DrakkarState/Project/Creation/WorkspaceCreationError.swift",
        "Sources/DrakkarState/Project/ProjectDialog.swift",
        "Sources/DrakkarState/Project/WorkspaceSettings/WorkspaceSetupQuestion.swift",
        "Sources/DrakkarServices/Claude/SandboxHomes.swift",
        "Sources/DrakkarState/App/HookListening.swift",
        "Sources/DrakkarState/Agents/AgentRuns.swift",
        "Sources/DrakkarState/App/AppStateKeeper.swift",
        "Sources/DrakkarState/App/ThisMacAwake.swift",
        "Sources/DrakkarState/App/SettingsEchoes.swift",
        "Sources/DrakkarState/App/AppSettings.swift",
        "Sources/DrakkarState/App/Preferences.swift",
        "Sources/DrakkarState/App/KnownProjects.swift",
        "Sources/DrakkarState/App/KnownProjectsReading.swift",
        "Sources/DrakkarState/Project/ProjectStore.swift",
        "Sources/DrakkarState/Project/ProjectModel.swift",
        "Sources/DrakkarState/Project/ProjectApp.swift",
        "Sources/DrakkarState/Project/ProjectWindowApp.swift",
        "Sources/DrakkarState/Project/Git/ProjectGitState+Refresh.swift",
        "Sources/DrakkarState/Project/Watch/ProjectStore+Watch.swift",
        "Sources/DrakkarState/Project/Watch/ProjectWatch.swift",
        "Sources/DrakkarState/Project/Worktrees/",
        "Sources/DrakkarState/Project/AgentCopies/CopyRefs.swift",
        "Sources/DrakkarState/Project/Watch/GitRefreshScope.swift",
        "Sources/DrakkarState/Project/Watch/WorktreeEventFilter.swift",
    )

    /// The panes and splits of a tab.
    static let tabs = [
        "Sources/DrakkarState/Tabs/",
        "Sources/DrakkarState/Project/Tabs/ProjectTabs+Open.swift",
        "Sources/DrakkarState/Project/Tabs/ProjectTabs.swift",
        "Sources/DrakkarState/Project/Tabs/PanePrograms.swift",
        "Sources/DrakkarUI/Tabs/PaneView.swift",
        "Sources/DrakkarUI/Tabs/ExitStrip.swift",
        "Sources/DrakkarUI/Tabs/TabContentView.swift",
        "Sources/DrakkarUI/Panes/SplitView.swift",
        "Sources/DrakkarUI/Panes/PaneNavigation.swift",
    ]

    /// ⌘N and the question that sets workspaces up.
    static let newWorkspace = [
        "Sources/DrakkarState/Project/Creation/WorkspaceCreation+Workspaces.swift",
        "Sources/DrakkarState/Project/Creation/WorkspaceCreation.swift",
        "Sources/DrakkarState/Project/Creation/NewWorkspaceProject.swift",
        "Sources/DrakkarState/Project/Creation/WorkspaceCreation+SetupQuestion.swift",
        "Sources/DrakkarState/Project/Tabs/ProjectTabs+NewAgents.swift",
        "Sources/DrakkarState/Project/Setup/WorkspaceSetups+Run.swift",
        "Sources/DrakkarState/Project/Setup/WorkspaceSetups.swift",
        "Sources/DrakkarState/Project/Creation/BranchNameProblem.swift",
        "Sources/DrakkarServices/Worktree/GitWorktreeManager.swift",
        "Sources/DrakkarProtocol/Workspaces/HostWorkspaceMaker.swift",
        "Sources/DrakkarProtocol/Workspaces/WorkspaceCall.swift",
        "Sources/DrakkarHost/Workspaces/WorkspaceService.swift",
        "Sources/DrakkarHost/Workspaces/CreationJob.swift",
        "Sources/DrakkarHost/Workspaces/DiskWorkspaceMaker.swift",
        "Sources/DrakkarHost/Workspaces/WorkspaceFileCopier.swift",
        "Sources/DrakkarModel/Worktrees/CopyListGit.swift",
        "Sources/DrakkarHost/Workspaces/WorktreeMarkers.swift",
        "Sources/DrakkarHostDarwin/DarwinCopy.swift",
        "Sources/DrakkarUI/Dialogs/ProjectDialogs.swift",
        "Sources/DrakkarUI/Components/Dialog.swift",
    ]

    /// Delete… in the row menu, through Review, to the trash.
    static let deleteWorkspace = [
        "Sources/DrakkarUI/Review/ReviewCoordinator.swift",
        "Sources/DrakkarUI/Review/DeleteDialog.swift",
        "Sources/DrakkarUI/Review/ReviewDialogParts.swift",
        "Sources/DrakkarState/Review/ReviewCenter.swift",
        "Sources/DrakkarState/Review/ReviewStore.swift",
        "Sources/DrakkarState/Review/Finish/ReviewFinish+Delete.swift",
        "Sources/DrakkarState/Review/ReviewTypes.swift",
        "Sources/DrakkarState/Project/Tabs/ProjectTabs+Retired.swift",
        "Sources/DrakkarState/Review/HostDeletes+RetiredTabs.swift",
        "Sources/DrakkarState/App/TrashKeeper.swift",
        "Sources/DrakkarProtocol/Workspaces/HostWorkspaceMaker+Removal.swift",
        "Sources/DrakkarModel/Worktrees/WorkspaceRemoval.swift",
        "Sources/DrakkarHost/Workspaces/DiskWorkspaceMaker+Removal.swift",
        "Sources/DrakkarHost/Workspaces/DiskWorkspaceMaker+Trash.swift",
        "Sources/DrakkarHost/Workspaces/WorktreeTrash.swift",
        "Sources/DrakkarHost/Workspaces/WorktreeEntries.swift",
        "Sources/DrakkarHost/Workspaces/ScriptRuns.swift",
        "Sources/DrakkarHost/Storage/TrashTeardownLedger.swift",
        "Sources/DrakkarUI/Components/PopupMenu.swift",
        "Sources/DrakkarUI/Components/MenuItem.swift",
        "Sources/DrakkarUI/Components/MenuOutline.swift",
        "Sources/DrakkarUI/Components/MenuParts.swift",
        "Sources/DrakkarUI/Components/MenuRowView.swift",
        "Sources/DrakkarUI/Components/MenuSearchRow.swift",
        "Sources/DrakkarUI/Components/Dialog.swift",
    ]

    /// The way to this Mac's git: its client, the `git.*` calls the engine serves and the git it runs them on.
    static let hostGit = [
        "Sources/DrakkarProtocol/Git/",
        "Sources/DrakkarProtocol/RPC/StreamedAnswer.swift",
        "Sources/DrakkarHost/Calls/",
        "Sources/DrakkarHost/Git/GitService.swift",
        "Sources/DrakkarHost/Git/CLIGitClient.swift",
        "Sources/DrakkarHost/Git/GitOutput.swift",
        "Sources/DrakkarModel/Process/ProcessRunner.swift",
    ]

    /// The way to this Mac's files: their client, the `files.*` and `search.text` calls, the disk they run on and the
    /// folder watcher of the platform.
    static let hostFiles = [
        "Sources/DrakkarProtocol/Files/",
        "Sources/DrakkarProtocol/RPC/StreamedAnswer.swift",
        "Sources/DrakkarProtocol/RPC/HostError.swift",
        "Sources/DrakkarHost/Calls/",
        "Sources/DrakkarHost/Files/",
        "Sources/DrakkarHost/Platform/HostPlatform.swift",
        "Sources/DrakkarHostDarwin/DarwinPlatform.swift",
        "Sources/DrakkarHostDarwin/FSEventsWatcher.swift",
        "Sources/DrakkarModel/Files/",
        "Sources/DrakkarModel/Text/SHA256Digest.swift",
        "Sources/DrakkarModel/Git/GrepParser.swift",
    ]

    /// Review's rollback of blocks on the host: `review.rollbackHunk` and what it runs.
    static let hostReview = [
        "Sources/DrakkarHost/Review/",
        "Sources/DrakkarModel/Review/BlockRollbackRequest.swift",
        "Sources/DrakkarModel/Git/ChangeBlock.swift",
    ]

    /// The notice center, the stack of a window, what its notices show and the sounds they play.
    ///
    /// Copied posts there too; a scenario copies only where it can give a pasteboard of its own, as the general one
    /// is the user's.
    static let notices = [
        "Sources/DrakkarState/Notices/",
        "Sources/DrakkarUI/Notices/",
        "Sources/DrakkarUI/Components/NoticeView.swift",
        "Sources/DrakkarUI/Components/NoticeFace.swift",
        "Sources/DrakkarUI/Components/CopyNotice.swift",
        "Sources/Drakkar/Debug/Scenarios/ScenarioNotices.swift",
    ]

    /// The notices and rings of agents that finished or wait.
    static let agentNotices =
        notices + [
            "Sources/DrakkarState/App/AppWindows.swift",
            "Sources/DrakkarState/Project/ProjectStore+Unseen.swift",
        ]

    /// The value of `DRAKKAR_SCENARIO` that prints ``listing`` instead of running a scenario.
    static let listRequest = "--list"
    /// The value of `DRAKKAR_SCENARIO` that reads changed files from stdin, one a line, and prints their
    /// ``ScenarioPlan`` instead of running a scenario.
    static let changedRequest = "--changed"
    static let quickRequest = "--quick"
    /// The value of `DRAKKAR_SCENARIO` that prints the private ssh folder the launches on `DRAKKAR_SCENARIO_ROOT`
    /// make, so the script removes the run's own folder and no other.
    static let sshFolderRequest = "--ssh-folder"
    /// The value of `DRAKKAR_SCENARIO` that removes what site-shots and promo left in `~/Projects` (``DemoFolders``).
    static let clearDemoRequest = "--clear-demo"

    /// The scenario named `name`.
    ///
    /// - Throws: ``ScenarioSetupError`` for an unknown name or a catalog that lists one twice.
    static func named(_ name: String) throws(ScenarioSetupError) -> Scenario {
        let problems = catalog.problems + tools.problems
        guard problems.isEmpty else { throw .brokenCatalog(problems) }
        guard let scenario = catalog[name] ?? tools[name] else {
            throw .unknownScenario(name, known: catalog.names + tools.names)
        }
        return scenario
    }

    /// Runs that go only by name.
    ///
    /// Never in a full run, `--block` or `--changed`: two film the window for minutes and check nothing, site-shots needs
    /// Docker and the network, and the codex-…live ones spend turns of the user's account. Listed with ``manual`` in the fifth column.
    static let tools = ScenarioCatalog<Scenario>([
        ("site-shots", SiteShotsScenario.scenario),
        ("promo", PromoScenario.scenario),
        ("codex-live", CodexLiveScenario.scenario),
        ("codex-flow-live", CodexFlowLiveScenario.scenario),
    ])

    /// The fifth column of ``listing`` for a run of ``tools``.
    static let manual = "manual"

    /// `server` for a scenario that connects one, `server agents` for one whose agents work there.
    private static func server(of scenario: Scenario) -> String {
        guard scenario.needsServer else { return "" }
        return scenario.serverRunsAgents ? "server agents" : "server"
    }

    /// One line per scenario: its name, block, summary, covered paths, what it needs (`server`, `agents` there,
    /// ``manual`` or nothing) and the whole seconds a launch may take, a tab between them and a space between the paths.
    static var listing: String {
        let rows = catalog.names.compactMap { name in
            catalog[name].map { row(name, $0, needs: server(of: $0)) }
        }
        let manualRows = tools.names.compactMap { name in
            tools[name].map {
                row(name, $0, needs: [server(of: $0), manual].filter { !$0.isEmpty }.joined(separator: " "))
            }
        }
        return (rows + manualRows).joined(separator: "\n")
    }

    /// One line of ``listing``.
    private static func row(_ name: String, _ scenario: Scenario, needs: String) -> String {
        let seconds = (scenario.timeLimit ?? ScenarioRun.timeLimit).components.seconds
        return [
            name, scenario.block.rawValue, scenario.summary, scenario.covers.entries.joined(separator: " "), needs,
            String(seconds),
        ]
        .joined(separator: "\t")
    }

    /// Prints ``listing``, the plan for the changed files on stdin or the run's private ssh folder, or clears the demo
    /// folders, when the environment asks for it (`DRAKKAR_SCENARIO=--list`, `--changed`, `--ssh-folder` or
    /// `--clear-demo`) rather than for a run.
    ///
    /// The plan needs the repository root as the current folder: a covered path that is not there fails
    /// it, since a renamed file would silently stop running its scenarios; a changed file that is not there
    /// was deleted, and is not app code left to cover.
    ///
    /// - Returns: The exit status, or nil when the environment asks for a run.
    static func answerRequest(environment: [String: String] = ProcessInfo.processInfo.environment) -> Int32? {
        guard environment["DRAKKAR_HARNESS"] == ScenarioRun.harness else { return nil }
        let request = environment["DRAKKAR_SCENARIO"]
        if request == sshFolderRequest { return printSSHFolder(root: environment["DRAKKAR_SCENARIO_ROOT"]) }
        if request == clearDemoRequest { return clearDemo() }
        guard request == listRequest || request == changedRequest || request == quickRequest else { return nil }
        let unknown = alwaysInQuickRun.subtracting(catalog.names).sorted().map {
            "alwaysInQuickRun lists \($0), which is no scenario"
        }
        let problems = catalog.problems + unknown + (request == listRequest ? [] : missingPaths)
        guard problems.isEmpty else {
            FileHandle.standardError.write(Data((problems.joined(separator: "\n") + "\n").utf8))
            return 1
        }
        if request == listRequest {
            ScenarioOutput.line(listing)
            return 0
        }
        let input = String(bytes: FileHandle.standardInput.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let scenarios = catalog.names.compactMap { name in catalog[name].map { (name: name, paths: $0.covers) } }
        let changed = input.components(separatedBy: "\n").filter { !$0.isEmpty }
        let gone = Set(changed.filter { !FileManager.default.fileExists(atPath: $0) })
        let toolPaths = tools.names.compactMap { tools[$0]?.covers }
        let plan = ScenarioPlan(
            changed: changed,
            scenarios: scenarios,
            shared: shared,
            gone: gone,
            manual: toolPaths,
            unitTested: unitTested,
            alwaysInQuickRun: request == quickRequest ? alwaysInQuickRun : nil
        )
        ScenarioOutput.line(plan.lines.joined(separator: "\n"))
        return 0
    }

    /// Clears the demo folders site-shots and promo left in `~/Projects` (``DemoFolders``).
    private static func clearDemo() -> Int32 {
        do {
            _ = try DemoFolders.clear()
            return 0
        } catch {
            let reason = ErrorText.of(error)
            FileHandle.standardError.write(Data("Could not clear the demo folders in ~/Projects: \(reason)\n".utf8))
            return 1
        }
    }

    /// Prints the private ssh folder of the launches on the scenario root `root`.
    private static func printSSHFolder(root path: String?) -> Int32 {
        guard let path, let root = URL(absolutePath: path, isDirectory: true) else {
            FileHandle.standardError.write(Data("DRAKKAR_SCENARIO_ROOT is not an absolute path\n".utf8))
            return 1
        }
        ScenarioOutput.line(ServerWiring.privateFolder(of: LaunchEnvironment.scenarioFolder(root: root)))
        return 0
    }

    /// Covered paths missing from the current folder: a folder entry must be a folder, a file entry a file.
    private static var missingPaths: [String] {
        let owners =
            [("shared", shared), ("unitTested", unitTested)]
            + catalog.names.compactMap { name in catalog[name].map { (name, $0.covers) } }
        return owners.flatMap { owner, paths in
            paths.entries.compactMap { entry in
                var isFolder: ObjCBool = false
                let exists = FileManager.default.fileExists(atPath: entry, isDirectory: &isFolder)
                guard !exists || isFolder.boolValue != entry.hasSuffix("/") else { return nil }
                return "\(owner) covers \(entry), which is not in the repository"
                    + (exists ? (entry.hasSuffix("/") ? " as a folder" : " as a file") : "")
            }
        }
    }
}

/// What `Scripts/fake-claude.sh` prints; the scenarios look for it in the claude panes.
enum FakeClaude {
    /// The first line it prints when it starts.
    static let banner = "Fake claude is ready"
    /// Its answer to every line typed to it.
    static let reply = "Fake claude: done."
    /// What `edit <tool> <path>` prints when Drakkar's hook let the edit through.
    static let editAllowed = "Edit allowed."
    /// The start of what `edit <tool> <path>` prints when Drakkar's hook refused the edit; the reason follows.
    static let editRefused = "Edit refused: Drakkar refused this edit:"
    /// The start of what `edit <tool> <path>` prints when a hook of the flow refused the edit; its own words follow.
    static let hookRefused = "Edit refused: "
    /// What `stop` prints when Drakkar's `Stop` command hook exits 2, as Claude Code wakes the agent; its
    /// stderr follows.
    static let woken = "Woken: "
    /// What `stop` prints when that hook exits otherwise.
    static let notWoken = "Not woken."
    /// What `start` prints before the context Drakkar's `SessionStart` hook adds (`none` without one).
    static let context = "Context: "
    /// What `bg <command>` prints before the pids of what it left running.
    static let leftRunning = "Left running: "
    /// What a line holding the Esc byte prints.
    static let escReceived = "Esc received."
    /// What `env <name>` prints before the value of that variable in its environment (`unset` without one).
    static func environment(_ name: String) -> String { "Env \(name): " }
    static func question(_ command: String) -> String { "Allow \(command)? (y)" }
    static func running(_ command: String) -> String { "Running \(command)." }
    static func ran(_ command: String) -> String { "Ran \(command)." }
    /// The start of what a subagent's denied command prints; the words it got follow.
    static let refused = "Refused: "
    static let interrupted = "Interrupted."
    /// What `fail <status>` prints before it ends with that status.
    static let failed = "Fake claude failed."
    /// What `-p` with `FAKE_CLAUDE_COMMANDS` reports before a command that ended well.
    static let commandOK = "Command ok: "
    /// What `-p` with `FAKE_CLAUDE_COMMANDS` reports before a command that failed, as one its sandbox refused does.
    static let commandRefused = "Command refused: "

    /// Writes a program at `file` that runs fake claude with `variables` in its environment, for the agent path in
    /// Settings.
    ///
    /// The app's own environment stays as it was at launch: libghostty keeps reading the block it found then, and a
    /// `setenv` that outgrows it frees it under libghostty.
    ///
    /// - Parameters:
    ///   - file: Where the program goes.
    ///   - variables: `FAKE_CLAUDE_*` variables and their values.
    /// - Returns: The program's path.
    /// - Throws: When the program cannot be written.
    static func program(at file: URL, variables: [String: String]) throws -> String {
        let fakeClaude = ProcessInfo.processInfo.environment["DRAKKAR_FAKE_CLAUDE"] ?? ""
        let assignments = variables.sorted { $0.key < $1.key }.map { "\($0.key)=\(ShellQuote.quoted($0.value))" }
        let program = ShellQuote.quoted(fakeClaude)
        let script = "#!/bin/sh\nexec /usr/bin/env \(assignments.joined(separator: " ")) \(program) \"$@\"\n"
        try Data(script.utf8).write(to: file)
        let path = file.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        return path
    }
}

extension ScenarioContext {
    /// Waits until the agent process `pid`, whose tab closed with its folder, has ended: the hang-up kills what
    /// ignores it after 5 s, and the wait outlasts that.
    func requireEnded(_ pid: Int32, of agent: String = "claude") async throws {
        try await step("Wait for \(agent)'s process to end", within: .seconds(15)) {
        } expect: {
            try check(!disk.isRunning(pid), "\(agent)'s process \(pid) ended", got: "still running")
        }
    }

    /// Opens `repo` as Finder hands a folder over and returns its project window, once the project
    /// reads as a repository on its branch.
    func openProject(_ repo: URL) async throws -> NSWindow {
        var window: NSWindow?
        try await step("Open \(repo.lastPathComponent) as Finder hands a folder over") {
            user.openFromFinder(repo)
        } expect: {
            let project = try ui.project(at: repo)
            try check(
                project.repository.isGit,
                "\(repo.lastPathComponent) read as git",
                got: "\(project.repository)"
            )
            try check(project.main.branch != nil, "the branch of the main checkout read", got: "not yet")
            window = try ui.projectWindow(of: repo)
        }
        return try found(window, "the project window")
    }

    /// Makes `window` as small as the user can drag it, its `minSize`: what fits there fits everywhere.
    func useSmallestWindow(_ window: NSWindow) async throws {
        try await prepare(
            "The user makes the window its smallest, \(Int(window.minSize.width))×\(Int(window.minSize.height))"
        ) {
            window.setFrame(NSRect(origin: window.frame.origin, size: window.minSize), display: true)
            window.contentView?.layoutSubtreeIfNeeded()
            try check(
                window.frame.size == window.minSize,
                "the window at \(window.minSize)",
                got: "\(window.frame.size)"
            )
        }
    }

    /// Makes `window` fill its screen, as a user zooms it: room for a dialog to grow.
    func useWholeScreen(_ window: NSWindow) async throws {
        let screen = try found(window.screen?.visibleFrame, "the window's screen")
        try await prepare("The user makes the window fill the screen, \(Int(screen.width))×\(Int(screen.height))") {
            window.setFrame(screen, display: true)
            window.contentView?.layoutSubtreeIfNeeded()
            try check(window.frame == screen, "the window at \(screen.size)", got: "\(window.frame.size)")
        }
    }

    /// Fails unless `url`, symlinks resolved, lies inside the scenario's root: what the run writes must
    /// never land in the user's folders, even through a broken sandbox.
    func requireInsideRoot(_ url: URL, _ what: String) throws {
        let resolvedRoot = PathKey.normalized(root.url)
        let resolved = PathKey.normalized(url)
        try check(PathKey.isStrictlyInside(resolved, resolvedRoot), "\(what) inside \(resolvedRoot)", got: resolved)
    }

    /// The last lines of a terminal screen, for a failure message.
    func tail(_ screen: String) -> String {
        let lines = screen.split(separator: "\n", omittingEmptySubsequences: true).suffix(4)
        return lines.isEmpty ? "an empty screen" : "the screen ending “\(lines.joined(separator: " ⏎ "))”"
    }

    /// The claude pane of the active tab of `project`, once the stand-in claude printed its banner there.
    func runningClaude(in project: ProjectStore) throws -> PaneModel {
        let tab = try found(project.activeTab, "an active tab")
        try check(tab.primaryKind == .claude, "a claude tab", got: "a \(tab.primaryKind) tab")
        let pane = try found(tab.agentPane, "a claude pane in the tab")
        let screen = try ui.screen(of: pane)
        try check(screen.contains(FakeClaude.banner), "“\(FakeClaude.banner)” in the pane", got: tail(screen))
        return pane
    }

    /// The × of the notice whose title is `title`.
    func noticeCloseButton(of title: NSTextField) throws -> ChromeButton {
        let notice = try found(
            sequence(first: title as NSView, next: \.superview).first { $0 is NoticeView },
            "the notice of “\(title.stringValue)”"
        )
        return try noticeCloseButton(of: notice)
    }

    /// The × of `notice`.
    func noticeCloseButton(of notice: NSView) throws -> ChromeButton {
        try found(
            UIProbe.subtree(notice).compactMap { $0 as? ChromeButton }.first { $0.toolTip == "Dismiss" },
            "the × of the notice"
        )
    }

    /// True when a notice on screen in `window` tells `text`: alone, or after the place it comes from.
    func noticeTells(_ text: String, in window: NSWindow) -> Bool {
        ui.views(in: window).compactMap { $0 as? NoticeView }.contains { notice in
            UIProbe.subtree(notice).compactMap { ($0 as? NSTextField)?.stringValue }.contains {
                $0 == text || $0.hasSuffix(" · " + text)
            }
        }
    }

    /// The notice on screen in `window` titled `title` whose line under the title, when given, reads `text`.
    ///
    /// That line is the place and what it tells, `backend · main · tab 2 · rate limit`. A notice fading out
    /// does not count.
    func notice(_ title: String, saying text: String? = nil, in window: NSWindow) throws -> NoticeView {
        let shown = ui.views(in: window).compactMap { $0 as? NoticeView }.filter { !$0.isLeaving }
        let texts = { (notice: NoticeView) in
            UIProbe.subtree(notice).compactMap { ($0 as? NSTextField)?.stringValue }.filter { !$0.isEmpty }
        }
        let match = shown.first { notice in
            let words = texts(notice)
            return words.contains(title) && (text.map(words.contains) ?? true)
        }
        guard let match else {
            let described = shown.map { "“\(texts($0).joined(separator: " | "))”" }
            throw ScenarioCheckFailure(
                expected: "a notice “\(title)”" + (text.map { " saying “\($0)”" } ?? ""),
                actual: described.isEmpty ? "no notice" : "notices: \(described.joined(separator: ", "))"
            )
        }
        // A new notice's links have no frame until the next layout pass, which comes before a user could click one.
        match.layoutSubtreeIfNeeded()
        return match
    }

    /// Fails unless the terminal of `pane` has the keyboard in `window`.
    func requireTyping(into pane: PaneModel, in window: NSWindow) throws {
        let terminal = try ui.terminal(of: pane)
        let focused = ui.focus(in: window)
        try check(window.firstResponder === terminal, "the pane's terminal focused", got: "\(focused) focused")
    }
}
#endif
