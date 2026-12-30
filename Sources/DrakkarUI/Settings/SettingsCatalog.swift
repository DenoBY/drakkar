import DrakkarCore
import DrakkarModel
import DrakkarState
import Foundation

/// A row of a settings page, as the search sees it.
struct SettingsEntry: Hashable {
    var page: SettingsPage
    /// Stable key the page uses to highlight the row and scroll to it.
    var id: String
    /// The caps heading the row sits under.
    var group: String?
    /// The label on the left; empty for a row that goes on from the one above.
    var label: String
    /// The switch's sentence, or the control's own words.
    var sentence: String?
    /// More words the search looks through: options, hints, synonyms.
    var words: [String] = []

    /// What the row is called: its label, or its sentence when it has no label.
    var name: String {
        label.isEmpty ? sentence ?? "" : label
    }

    /// True when every word of the query is somewhere in the page, heading, row or its words.
    func matches(_ tokens: [String]) -> Bool {
        let haystack = [page.title, group, label, sentence].compactMap(\.self) + words
        return tokens.allSatisfy { token in
            haystack.contains { $0.range(of: token, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }
}

/// The fixed rows of the settings pages.
///
/// A page draws such a row by its key, with the label from
/// ``SettingsCatalog``, so a new row cannot miss the search.
enum SettingsKey: String, CaseIterable {
    case start, quit, pane, tab, sleep, updates
    case theme, uiSize, font, termSize, preview
    case shell, scrollback, cursor, option, copy
    case mainAgent, agentPath, statusBarShow, sidebarShow
    case scratchFolder, scratchMode
    case notifyNeedsYou, notifyFinished, notifyProject, notifyTerminal, notifyGit, notifyServer, notifyApp, dock
    case flowList, flowProjects, flowLines
    case connectionList
    case machineList
    case deviceList
    case proxyList, proxyAddress, proxySignIn, proxyBypass, proxyCheck
    case automationMode, automationList
    case worktrees, branchTypes, deleteBranch, agentWorkspaces, fetch, review
    case excludedFolders
    case languageServers
    case layout

    var label: String { entry.label }

    var switchSentence: String { entry.sentence ?? "" }

    /// The row as the search sees it.
    var entry: SettingsEntry {
        func row(
            _ page: SettingsPage,
            _ group: SettingsHeading?,
            _ label: String,
            _ sentence: String? = nil,
            words: [String]
        ) -> SettingsEntry {
            SettingsEntry(
                page: page,
                id: rawValue,
                group: group?.rawValue,
                label: label,
                sentence: sentence,
                words: words
            )
        }
        func notice(_ category: NoticeCategory) -> SettingsEntry {
            row(
                .notifications,
                nil,
                category.settingsTitle,
                words: [
                    category.settingsExplanation, "notify", "alert", SettingsWords.inWindow, SettingsWords.macOS,
                    "banner", SettingsWords.sound, SettingsWords.chooseFile,
                ]
            )
        }
        return switch self {
        case .start:
            row(
                .general,
                .startup,
                "On start",
                words: SettingsWords.onStart.map(\.label) + ["startup", "launch", "restore", "resume"]
            )
        case .quit:
            row(
                .general,
                .closing,
                "Quit",
                "Ask before quitting while agents are working",
                words: ["confirm", "exit"]
            )
        case .pane:
            row(
                .general,
                .closing,
                "Close pane",
                "Ask before closing a pane or tab with a running program",
                words: ["confirm", "split", "shell", "⌘W", "×", "Close other tabs"]
            )
        case .tab:
            row(
                .general,
                .closing,
                "Close tab",
                "Ask before closing a tab with a working agent",
                words: ["confirm", "Keep running in the background", "stop"] + AgentKind.offered.map(\.displayName)
            )
        case .sleep:
            row(
                .general,
                .sleep,
                "Sleep",
                "Keep this Mac awake while its agents work",
                words: ["awake", "caffeinate", "power", SettingsWords.onBattery, "lid"]
            )
        case .updates:
            row(
                .general,
                .updates,
                "Updates",
                "Check for updates automatically",
                words: ["version", "release", "upgrade", "download", "install", "restart", SettingsWords.checkNow]
            )
        case .theme:
            row(
                .appearance,
                .theme,
                "Theme",
                words: SettingsWords.themes.map(\.label) + ["colours", "colors", "dark", "light"]
            )
        case .uiSize:
            row(.appearance, .fonts, "Interface font size", words: ["text size", "zoom"])
        case .font:
            row(.appearance, .fonts, "Terminal font", words: ["Monospaced fonts", DesignTokens.Font.mono, "typeface"])
        case .termSize:
            row(.appearance, .fonts, "Terminal font size", words: ["text size", "zoom", "⌘+", "⌘-", "⌘0"])
        case .preview:
            row(.appearance, .fonts, "Preview", words: ["sample"])
        case .shell:
            row(.terminal, nil, "Shell", words: [SettingsWords.loginShell, "zsh", "bash", "fish", "nu"])
        case .scrollback:
            row(.terminal, nil, "Scrollback", words: [SettingsWords.scrollbackUnit, "history", "buffer"])
        case .cursor:
            row(.terminal, nil, "Cursor at prompt", words: SettingsWords.cursor.map(\.label) + ["caret"])
        case .option:
            row(
                .terminal,
                nil,
                "Option key",
                words: SettingsWords.optionKey.map(\.label) + ["Alt", "⌥", "Emacs", "word jumps"]
            )
        case .copy:
            row(.terminal, nil, "Copy on select", "Copy selected text to the clipboard", words: ["selection", "paste"])
        case .mainAgent:
            row(
                .agents,
                nil,
                "Main agent",
                words: AgentKind.offered.map(\.productName) + ["default", "new tab", "new workspace"]
            )
        case .agentPath:
            row(
                .agents,
                .programs,
                AgentKind.offered.map(\.displayName).joined(separator: ", "),
                words: AgentKind.offered.map(\.productName)
                    + ["PATH", SettingsWords.choose, "binary", "executable"]
            )
        case .statusBarShow:
            row(
                .agents,
                .statusBar,
                "Show",
                words: StatusBarPart.inStatusBar.map(\.label)
                    + ["Status bar", "Status line", "statusLine", "usage", "tokens", "model"]
            )
        case .sidebarShow:
            row(
                .agents,
                .sidebar,
                "Show",
                words: [StatusBarPart.limits.label, "Sidebar", "usage", "limits", "subscription", "reset", "pace"]
            )
        case .scratchFolder:
            row(
                .scratch,
                nil,
                "Folder",
                words: [
                    SettingsWords.change, SettingsWords.useDefault, "working directory", "rules", "skills",
                ] + AgentKind.offered(for: .scratch).flatMap { [$0.displayName, $0.productName] }
            )
        case .scratchMode:
            row(
                .scratch,
                .permissionMode,
                "Permission mode",
                words: AgentKind.offered(for: .scratch).flatMap(\.permissionModes).flatMap {
                    [$0.label, $0.explanation]
                }
                    + [SettingsWords.unsafeMode]
            )
        case .notifyNeedsYou: notice(.needsYou)
        case .notifyFinished: notice(.finished)
        case .notifyProject: notice(.projectChanged)
        case .notifyTerminal: notice(.terminal)
        case .notifyGit: notice(.gitReview)
        case .notifyServer: notice(.server)
        case .notifyApp: notice(.app)
        case .dock:
            row(.notifications, nil, "", "Count agents that need you on the Dock icon", words: ["badge", "notify"])
        case .flowList:
            row(
                .flows,
                nil,
                "Flow",
                words: [
                    "New flow", "Duplicate", "Rename", "Set as default", "default flow", "Delete flow", "Export",
                    "Import", "Show in Finder",
                    "workflow", "how the agent works",
                ]
            )
        case .flowProjects:
            row(
                .flows,
                nil,
                "Projects…",
                "Which projects start the agent with this flow",
                words: ["Used by", "default", "project"]
            )
        case .flowLines:
            row(
                .flows,
                nil,
                "Add",
                words: FlowPlace.Kind.allCases.map(FlowsPage.kindLabel) + [
                    "Group", "agent", "model", "command", "check", "tests", "review", "Ask agent to change",
                    "hook", "hooks.json", "event", "matcher", "History", "Allow", "checkbox", "Undo", "Rename",
                    "Duplicate", "Reveal in Finder", "file",
                ]
            )
        case .connectionList:
            row(
                .connections,
                nil,
                "Connections",
                words: [
                    "Add connection", "MCP server", "SSH", "Secret", "Keychain", "mcpServers", "JSON",
                    "config", "Change secret", "Test connection", "Allow", "tools", "fingerprint", "token", "key",
                ]
            )
        case .machineList:
            row(
                .machines,
                nil,
                "Machines",
                words: [
                    "Connect a server", "server", "ssh", "drakkar-host", AgentKind.offered(for: .servers).productNames,
                    "sign-in",
                    "Git access", SettingsWords.removeMachine, SettingsWords.syncConnections,
                    SettingsWords.syncInstructions, "Logs", "Restart host",
                ]
            )
        case .deviceList:
            row(
                .devices,
                nil,
                "Devices",
                words: [
                    DevicesWords.addDevice, DevicesWords.removeDevice, DevicesWords.pairTitle, DevicesWords.newCode,
                    DevicesWords.qrCode, "iPhone", "iPad", "phone", "mobile", "encrypted",
                ]
            )
        case .proxyList:
            row(
                .proxy,
                nil,
                "Proxy",
                words: [
                    "This Mac", "server", "None", "Custom", "Same as This Mac", "HTTPS_PROXY", "HTTP_PROXY", "agents",
                    "network", "\(AgentKind.offered.productNames) settings", "settings.json", "loopback",
                ]
            )
        case .proxyAddress:
            row(.proxy, nil, "Address", words: ["HTTP", "HTTPS", "host", "port", "SOCKS", "http://host:port"])
        case .proxySignIn:
            row(.proxy, nil, "User", words: ["Password", "Keychain", "sign-in", "407", "authentication"])
        case .proxyBypass:
            row(.proxy, nil, "Bypass", words: ["NO_PROXY", "exceptions", "localhost", "127.0.0.1"])
        case .proxyCheck:
            row(
                .proxy,
                nil,
                "Check",
                words: ["reach", "test"] + AgentKind.offered.compactMap { $0.definition?.proxyProbe.host }
            )
        case .automationMode:
            row(
                .automations,
                nil,
                "Run automations",
                words: AutomationRunMode.allCases.map(\.title) + ["schedule", "background", "Login Items", "closed"]
            )
        case .automationList:
            row(
                .automations,
                nil,
                "Add",
                words: [
                    "automation", "prompt", "skill", "schedule", "cron", "Run now", "Stop all", "Run first",
                    "Run after",
                    "Show in Inbox", "if missed", "Project", "Tools", "Runs", "Allow", "agent", "model", "data",
                ]
            )
        case .worktrees:
            row(
                .git,
                .workspaces,
                "Location",
                words: [
                    "Worktrees folder", "worktrees", "folder", WorktreeLocation.defaultRoot, SettingsWords.choose,
                    SettingsWords.reset,
                ]
            )
        case .branchTypes:
            row(.git, .workspaces, "Branch types", words: ["feature", "fix", "chore", "branch name", "prefix"])
        case .deleteBranch:
            row(
                .git,
                .workspaces,
                "Delete workspace",
                "Delete its branch when it is merged",
                words: ["merged", "clean up"]
            )
        case .agentWorkspaces:
            row(
                .git,
                .agentWorkspaces,
                "Agents",
                "Agents can create workspaces",
                words: ["Drakkar tools", "MCP", "subagents", "parallel"]
            )
        case .fetch:
            row(
                .git,
                .git,
                "Fetch",
                SettingsWords.fetch(everyMinutes: Settings().fetchIntervalMinutes),
                words: ["remote", "origin", "pull", "sync"]
            )
        case .review:
            row(.git, .review, "Open files as", words: SettingsWords.reviewOpenMode.map(\.label) + ["changes"])
        case .excludedFolders:
            row(
                .files,
                .everyProject,
                "Excluded folders",
                words: ["exclude", "node_modules", "vendor", "Find in files", "Open file", "Files tree", "ignore"]
            )
        case .languageServers:
            row(
                .languages,
                nil,
                "Language servers",
                words: [
                    "LSP", "lsp.json", SettingsWords.checkAgain, SettingsWords.installInTerminal, "completion",
                    "go to definition", "errors",
                ]
            )
        case .layout:
            row(
                .keymap,
                nil,
                "Keyboard layout",
                "Shortcuts follow the key, not the letter",
                words: ["Russian", "non-Latin", "shortcuts"]
            )
        }
    }

    /// The row of a category in the table of Settings › Notifications.
    static func notice(_ category: NoticeCategory) -> Self {
        switch category {
        case .needsYou: .notifyNeedsYou
        case .finished: .notifyFinished
        case .projectChanged: .notifyProject
        case .terminal: .notifyTerminal
        case .gitReview: .notifyGit
        case .server: .notifyServer
        case .app: .notifyApp
        }
    }
}

/// Every searchable row, page by page, in the words the pages show.
enum SettingsCatalog {
    static func entries(flowAgents: [AgentKind]) -> [SettingsEntry] {
        SettingsKey.allCases.map { key in
            var entry = key.entry
            if key == .flowLines { entry.words += FlowsPage.lineSearchWords(agents: flowAgents) }
            return entry
        } + fixedEntries
    }

    /// The rows of the keymap and the languages.
    private static let fixedEntries: [SettingsEntry] =
        Keymap.commands.map {
            SettingsEntry(
                page: .keymap,
                id: "key." + $0.id,
                group: $0.group,
                label: $0.name,
                words: [$0.defaultKeys, "shortcut"]
            )
        }
        + LanguageServerCatalog.entries(builtIn: BuiltInLanguageServers.file, user: nil).map { entry in
            SettingsEntry(
                page: .languages,
                id: "lang." + entry.language,
                label: LanguageServerCatalog.name(of: entry.language),
                words: (entry.config.extensions ?? []) + (entry.config.command?.prefix(1) ?? [])
            )
        }

    /// Entries of `entries` with every word of `query` in them, ignoring case; every entry for an empty query.
    static func matches(_ query: String, in entries: [SettingsEntry]) -> [SettingsEntry] {
        let tokens = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return entries }
        return entries.filter { $0.matches(tokens) }
    }

    /// The page to show for `results`: `current` while it has a match, else the first page with one.
    static func page(for results: [SettingsEntry], current: SettingsPage) -> SettingsPage {
        if results.contains(where: { $0.page == current }) { return current }
        return SettingsPage.allCases.first { page in results.contains { $0.page == page } } ?? current
    }
}
