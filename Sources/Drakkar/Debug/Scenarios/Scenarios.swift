import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// The end-to-end scenarios by name: `DRAKKAR_SCENARIO=<name>`, `Scripts/scenarios.sh <name>`.
///
/// A new scenario is a file in this folder with a ``Scenario`` and one line here.
enum Scenarios {
    static let catalog = ScenarioCatalog<Scenario>([
        ("open-project", OpenProjectScenario.scenario),
        ("workspace", WorkspaceScenario.scenario),
        ("split-close", SplitCloseScenario.scenario),
        ("branch-switch", BranchSwitchScenario.scenario),
        ("merge-in-progress", MergeInProgressScenario.scenario),
        ("rebase-in-progress", RebaseInProgressScenario.scenario),
        ("review-rollback", ReviewRollbackScenario.scenario),
        ("agent-files", AgentFilesScenario.scenario),
        ("tabs", TabsScenario.scenario),
        ("flow-sets", FlowSetsScenario.scenario),
        ("second-launch", SecondLaunchScenario.scenario),
        ("files-editor", FilesEditorScenario.scenario),
        ("sessions", SessionsScenario.scenario),
        ("settings", SettingsScenario.scenario),
        ("agent-copies", AgentCopiesScenario.scenario),
        ("tab-rows", TabRowsScenario.scenario),
        ("language-server", LanguageServerScenario.scenario),
        ("unseen-ring", UnseenRingScenario.scenario),
        ("workspace-settings", WorkspaceSettingsScenario.scenario),
        ("agent-copy-files", AgentCopyFilesScenario.scenario),
        ("merge-tool", MergeToolScenario.scenario),
        ("retired-tab", RetiredTabScenario.scenario),
        ("waiting-agents", WaitingAgentsScenario.scenario),
        ("tools-notice", ToolsNoticeScenario.scenario),
    ])

    /// The value of `DRAKKAR_SCENARIO` that prints ``listing`` instead of running a scenario.
    static let listRequest = "--list"

    /// The scenario named `name`.
    ///
    /// - Throws: ``ScenarioSetupError`` for an unknown name or a catalog that lists one twice.
    static func named(_ name: String) throws(ScenarioSetupError) -> Scenario {
        guard catalog.problems.isEmpty else { throw .brokenCatalog(catalog.problems) }
        guard let scenario = catalog[name] else { throw .unknownScenario(name, known: catalog.names) }
        return scenario
    }

    /// One line per scenario: its name, a tab, its summary.
    static var listing: String {
        catalog.names.map { "\($0)\t\(catalog[$0]?.summary ?? "")" }.joined(separator: "\n")
    }

    /// ``listing`` when the environment asks for it (`DRAKKAR_SCENARIO=--list`) rather than for a run.
    static func requestedListing(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        guard environment["DRAKKAR_HARNESS"] == ScenarioRun.harness,
            environment["DRAKKAR_SCENARIO"] == listRequest
        else { return nil }
        return listing
    }
}

/// What `Scripts/fake-claude.sh` prints; the scenarios look for it in the claude panes.
enum FakeClaude {
    /// The first line it prints when it starts.
    static let banner = "Fake claude is ready"
    /// Its answer to every line typed to it.
    static let reply = "Fake claude: done."
}

extension ScenarioContext {
    /// Opens `repo` as Finder hands a folder over and returns its project window, once the project
    /// reads as a repository on its branch.
    func openProject(_ repo: URL) async throws -> NSWindow {
        var window: NSWindow?
        try await step("Open \(repo.lastPathComponent) as Finder hands a folder over") {
            user.openFromFinder(repo)
        } expect: {
            let project = try ui.project(at: repo)
            try check(project.repository.isGit, "\(repo.lastPathComponent) read as git", got: "\(project.repository)")
            try check(project.main.branch != nil, "the branch of the main checkout read", got: "not yet")
            window = try ui.projectWindow(of: repo)
        }
        return try found(window, "the project window")
    }

    /// Fails unless `url`, symlinks resolved, lies inside the scenario's root: what the run writes must
    /// never land in the user's folders, even through a broken sandbox.
    func requireInsideRoot(_ url: URL, _ what: String) throws {
        let resolvedRoot = root.url.resolvingSymlinksInPath().path(percentEncoded: false)
        let prefix = resolvedRoot.hasSuffix("/") ? resolvedRoot : resolvedRoot + "/"
        let resolved = url.resolvingSymlinksInPath().path(percentEncoded: false)
        try check(resolved.hasPrefix(prefix), "\(what) inside \(prefix)", got: resolved)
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
        return try found(
            UIProbe.subtree(notice).compactMap { $0 as? ChromeButton }.first { $0.toolTip == "Dismiss" },
            "the × of the notice"
        )
    }

    /// Fails unless the terminal of `pane` has the keyboard in `window`.
    func requireTyping(into pane: PaneModel, in window: NSWindow) throws {
        let terminal = try ui.terminal(of: pane)
        let focused = ui.focus(in: window)
        try check(window.firstResponder === terminal, "the pane's terminal focused", got: "\(focused) focused")
    }
}
