import AppKit
import DrakkarCore
import DrakkarState
import Observation
import os

/// A page of the Settings window.
package enum SettingsPage: String, CaseIterable, Sendable, Identifiable {
    case general, appearance, terminal, agents, git, languages, keymap

    package var id: String { rawValue }

    /// Title in the list and over the page.
    var title: String {
        switch self {
        case .general: "General"
        case .appearance: "Appearance"
        case .terminal: "Terminal"
        case .agents: "Agents"
        case .git: "Workspaces & Git"
        case .languages: "Languages"
        case .keymap: "Keymap"
        }
    }

    /// Icon path of the list item, from `Settings.dc.html`.
    var icon: String {
        switch self {
        case .general: "M4 21v-7M4 10V3M12 21v-9M12 8V3M20 21v-5M20 12V3M1 14h6M9 8h6M17 16h6"
        case .appearance: "M4 7V4h16v3M9 20h6M12 4v16"
        case .terminal: "m4 17 6-6-6-6M12 19h8"
        case .agents: "M12 3v18M3 12h18M5.6 5.6l12.8 12.8M18.4 5.6 5.6 18.4"
        case .git: "M6 3v12M21 6a3 3 0 1 1-6 0 3 3 0 0 1 6 0M9 18a3 3 0 1 1-6 0 3 3 0 0 1 6 0M18 9a9 9 0 0 1-9 9"
        case .languages: "m8 6-6 6 6 6M16 6l6 6-6 6"
        case .keymap: "M3 6h18v12H3zM7 10h.01M11 10h.01M15 10h.01M7 14h10"
        }
    }
}

/// A row of a settings page, as the search sees it.
struct SettingsEntry: Hashable {
    var page: SettingsPage
    /// Stable key the page uses to highlight the row.
    var id: String
    /// Words the search looks through: label, sentence, hint, options.
    var words: [String]
}

/// Every searchable row, page by page, in the words the pages show.
enum SettingsCatalog {
    static let entries: [SettingsEntry] =
        [
            SettingsEntry(
                page: .general,
                id: "start",
                words: ["On start", "Reopen projects and tabs", "Show Welcome", "startup"]
            ),
            SettingsEntry(page: .general, id: "quit", words: ["Quit", "Ask before quitting while agents are working"]),
            SettingsEntry(
                page: .general,
                id: "pane",
                words: ["Close pane", "Ask before ⌘W closes a pane with a running program"]
            ),
            SettingsEntry(
                page: .general,
                id: "sleep",
                words: ["Sleep", "Keep Mac awake while agents work", "awake", "caffeinate", "power"]
            ),
            SettingsEntry(
                page: .general,
                id: "updates",
                words: ["Updates", "Check for updates automatically", "version"]
            ),
            SettingsEntry(page: .appearance, id: "theme", words: ["Theme", "Darcula", "colours", "dark"]),
            SettingsEntry(page: .appearance, id: "uiSize", words: ["Interface font size", "Geist", "fonts"]),
            SettingsEntry(
                page: .appearance,
                id: "font",
                words: ["Terminal font", "Monospaced fonts", "JetBrains Mono"]
            ),
            SettingsEntry(page: .appearance, id: "termSize", words: ["Terminal font size", "fonts"]),
            SettingsEntry(page: .terminal, id: "shell", words: ["Shell", "Login shell", "zsh", "bash", "fish"]),
            SettingsEntry(page: .terminal, id: "scrollback", words: ["Scrollback", "lines per pane"]),
            SettingsEntry(page: .terminal, id: "cursor", words: ["Cursor", "Block", "Bar", "Underline"]),
            SettingsEntry(page: .terminal, id: "option", words: ["Option key", "Meta", "Alt", "⌥"]),
            SettingsEntry(page: .terminal, id: "copy", words: ["Copy on select", "clipboard"]),
            SettingsEntry(page: .agents, id: "claude", words: ["claude", "Programs", "PATH", "Choose"]),
            SettingsEntry(
                page: .agents,
                id: "statusLine",
                words: ["Status line", "statusLine", "Drakkar", "Mine", "Off", "claude"]
            ),
            SettingsEntry(
                page: .agents,
                id: "statusLineShow",
                words: ["Show", "Model", "Effort", "Context", "5h / week limits", "Cost", "status line"]
            ),
            SettingsEntry(
                page: .agents,
                id: "notifyWait",
                words: ["Notify", "notifications", "When an agent needs you"]
            ),
            SettingsEntry(
                page: .agents,
                id: "notifyDone",
                words: ["Notify", "notifications", "When an agent finishes"]
            ),
            SettingsEntry(
                page: .agents,
                id: "dock",
                words: ["Dock", "badge", "Count agents that need you on the Dock icon"]
            ),
            SettingsEntry(
                page: .git,
                id: "worktrees",
                words: ["Location", "Worktrees folder", "workspaces", "~/.drakkar/worktrees"]
            ),
            SettingsEntry(
                page: .git,
                id: "branchTypes",
                words: ["Branch types", "feature", "fix", "chore", "branch"]
            ),
            SettingsEntry(
                page: .git,
                id: "agentWorkspaces",
                words: ["Agent workspaces", "Agents can create workspaces", "MCP", "tools"]
            ),
            SettingsEntry(
                page: .git,
                id: "deleteBranch",
                words: ["Delete workspace", "Delete its branch when it is merged"]
            ),
            SettingsEntry(
                page: .git,
                id: "projects",
                words: ["Projects", "Workspace settings", "setup", "teardown", "copy", "workspace.json"]
            ),
            SettingsEntry(page: .git, id: "fetch", words: ["Fetch", "Fetch from remotes", "git"]),
            SettingsEntry(page: .git, id: "review", words: ["Open files as", "Diff", "Final code", "review"]),
            SettingsEntry(
                page: .keymap,
                id: "layout",
                words: ["Keyboard layout", "Shortcuts follow the key, not the letter"]
            ),
        ]
        + Keymap.commands.map {
            SettingsEntry(page: .keymap, id: "key." + $0.id, words: [$0.name, $0.defaultKeys, "shortcut"])
        }
        + languageEntries

    /// The built-in language servers by name, extensions and binary, plus the page itself.
    private static var languageEntries: [SettingsEntry] {
        let page = SettingsEntry(
            page: .languages,
            id: "lsp",
            words: ["Languages", "Language servers", "LSP", "lsp.json", "Check again", "Install in terminal"]
        )
        let servers = LanguageServerCatalog.entries(builtIn: BuiltInLanguageServers.file, user: nil).map { entry in
            SettingsEntry(
                page: .languages,
                id: "lang." + entry.language,
                words: [LanguageServerCatalog.name(of: entry.language)] + (entry.config.extensions ?? [])
                    + (entry.config.command?.prefix(1) ?? [])
            )
        }
        return [page] + servers
    }

    /// Entries whose words contain `query`, ignoring case; every entry for an empty query.
    static func matches(_ query: String) -> [SettingsEntry] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return entries }
        return entries.filter { entry in entry.words.contains { $0.localizedCaseInsensitiveContains(needle) } }
    }
}

/// State of the Settings window: page, search, open dropdown, the shortcut being recorded.
@Observable
package final class SettingsModel {
    package var page: SettingsPage = .general
    /// Text in the search field over the page list.
    package var query = "" {
        didSet { followSearch() }
    }
    /// Text in the search field over the shortcuts.
    var keymapQuery = ""
    /// The dropdown that is open, by row id.
    package var openMenu: String?
    /// The command waiting for its new shortcut.
    package var recording: String?
    /// Where `claude` is, once looked up.
    private(set) var claude: ClaudeCheck?
    /// The command of the user's own `statusLine` in Claude Code's settings: `nil` until looked up,
    /// an empty string when there is none.
    private(set) var ownStatusLine: String?

    @ObservationIgnored let app: AppStore
    @ObservationIgnored let updates: UpdateChecker
    /// Where the settings are saved, for the status bar.
    @ObservationIgnored let settingsPath: String
    @ObservationIgnored let monospacedFonts: [String]
    @ObservationIgnored let shells: [String]
    /// The login shell from the environment.
    @ObservationIgnored let loginShell: String
    /// Settings › Languages.
    @ObservationIgnored package let languages: LanguageServersStore
    /// Install in terminal: types a command in the frontmost project window and returns that
    /// project's name; `nil` when no project is open.
    @ObservationIgnored package var installInTerminal: ((String) -> String?)?
    /// Brings the pane of the last Install in terminal to the front.
    @ObservationIgnored package var showInstallPane: (() -> Void)?
    /// Opens the Workspace settings of a project over its window, from the PROJECTS list.
    @ObservationIgnored package var openWorkspaceSettings: ((ProjectStore) -> Void)?

    private static let log = Logger(subsystem: "dev.drakkar", category: "lsp")
    private static let knownShells = [
        "/bin/zsh", "/bin/bash", "/opt/homebrew/bin/bash", "/opt/homebrew/bin/fish", "/usr/local/bin/fish",
        "/opt/homebrew/bin/nu",
    ]

    /// Creates the model.
    ///
    /// - Parameters:
    ///   - app: Settings are read from and saved through it.
    ///   - updates: The update check, for Settings › General.
    ///   - languages: The language servers, for Settings › Languages.
    ///   - settingsPath: The settings file, shown at the bottom.
    package init(app: AppStore, updates: UpdateChecker, languages: LanguageServersStore, settingsPath: String) {
        self.app = app
        self.updates = updates
        self.languages = languages
        self.settingsPath = settingsPath
        loginShell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        shells = Self.knownShells.filter { FileManager.default.isExecutableFile(atPath: $0) }
        let families = Set(
            NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask)?.compactMap {
                NSFont(name: $0, size: DesignTokens.Text.body.size)?.familyName
            } ?? []
        )
        // Fonts whose names start with a dot are the system's private ones.
        let others = families.filter { !$0.hasPrefix(".") && $0 != DesignTokens.Font.mono }.sorted()
        monospacedFonts = [DesignTokens.Font.mono] + others
    }

    var settings: Settings { app.settings }

    /// Changes the settings and saves them; every listener gets them at once.
    func update(_ change: (inout Settings) -> Void) {
        var updated = app.settings
        change(&updated)
        guard updated != app.settings else { return }
        Task { await app.saveSettings(updated) }
    }

    /// Looks up `claude` again, for the Agents page.
    func checkClaude() {
        Task {
            let check = await app.locateClaude()
            claude = check
        }
    }

    /// Looks up the user's own status line again, for the Agents page.
    func checkStatusLine() {
        Task {
            ownStatusLine = await app.ownStatusLine() ?? ""
        }
    }

    /// True when Claude Code's settings name a `statusLine` command of the user's.
    var hasOwnStatusLine: Bool {
        !(ownStatusLine ?? "").isEmpty
    }

    /// The status line mode shown: the one chosen, or the default for the user's settings.
    var statusLineMode: StatusLineMode {
        settings.statusLineMode(userHasOwn: hasOwnStatusLine)
    }

    /// Uses the status line `mode`; running agents take it on their next update.
    func useStatusLine(_ mode: StatusLineMode) {
        update { $0.claudeStatusLine = mode }
    }

    /// Shows or hides a part of Drakkar's status line.
    func toggle(_ segment: StatusLineSegment) {
        update { $0.statusLineSegments[segment].toggle() }
    }

    /// Uses the `claude` the user picked, or the one on `PATH` for `nil`.
    func useClaude(at path: String?) {
        Task {
            if let path {
                await app.useClaude(at: path)
            } else {
                var updated = app.settings
                updated.claudePath = nil
                await app.saveSettings(updated)
            }
            claude = await app.locateClaude()
        }
    }

    // MARK: - Search

    /// Pages in the list: all of them, or the ones with a match while searching.
    var visiblePages: [SettingsPage] {
        let pages = Set(SettingsCatalog.matches(query).map(\.page))
        return SettingsPage.allCases.filter { pages.contains($0) }
    }

    /// Matches on `page` while searching, `nil` without a search.
    func matchCount(on page: SettingsPage) -> Int? {
        guard isSearching else { return nil }
        return SettingsCatalog.matches(query).count { $0.page == page }
    }

    var isSearching: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// True when the row matches the search, to highlight it.
    func isHighlighted(_ id: String) -> Bool {
        isSearching && SettingsCatalog.matches(query).contains { $0.id == id }
    }

    /// Shows a page with matches when the one shown has none.
    private func followSearch() {
        let pages = visiblePages
        if let first = pages.first, !pages.contains(page) { page = first }
    }

    /// Switches the page and closes what was open on the old one.
    func show(_ page: SettingsPage) {
        self.page = page
        openMenu = nil
        recording = nil
        languages.installing = nil
    }

    // MARK: - Languages

    /// True while a project window is open: Install in terminal needs a project to type in.
    var canInstallInTerminal: Bool {
        app.windows.contains { !$0.projects.isEmpty }
    }

    /// Types the install command of a missing server in the frontmost project, not run.
    func installInTerminal(_ listing: LanguageServerListing) {
        guard let command = listing.installCommand, let project = installInTerminal?(command) else { return }
        languages.installing = LanguageServersStore.InstallNote(language: listing.language, project: project)
    }

    /// Opens the user's `lsp.json` in the default editor, creating it with an empty list first.
    func openUserConfig() {
        Task {
            let url: URL
            do {
                url = try await languages.prepareUserConfig()
            } catch {
                Self.log.error("lsp.json not created: \(String(describing: error), privacy: .private)")
                return
            }
            if !NSWorkspace.shared.open(url) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
    }

    /// The status bar's path: `lsp.json` on Languages, the settings file elsewhere.
    var footerPath: String {
        page == .languages ? (languages.userConfigPath as NSString).abbreviatingWithTildeInPath : settingsPath
    }

    // MARK: - Shortcuts

    /// The commands of the Keymap list that match its search, by name or shortcut.
    var keymapCommands: [KeyCommand] {
        let needle = keymapQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return Keymap.commands }
        return Keymap.commands.filter { command in
            command.name.localizedCaseInsensitiveContains(needle)
                || Keymap.keys(of: command, in: settings.keymap).localizedCaseInsensitiveContains(needle)
        }
    }

    /// Gives `command` a new shortcut; its default one is stored as no change.
    func assign(_ shortcut: Shortcut, to command: KeyCommand) {
        recording = nil
        let keys = shortcut.text
        update { settings in
            if keys == Shortcut(command.defaultKeys)?.text {
                settings.keymap[command.id] = nil
            } else {
                settings.keymap[command.id] = keys
            }
        }
    }
}
