import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import Observation

/// A page of the Settings window, in the order of the list.
package enum SettingsPage: String, CaseIterable, Sendable, Identifiable {
    case general, appearance, keymap, notifications
    case terminal, scratch, files, languages
    case agents, flows, automations, connections
    case git
    case machines, devices, proxy

    /// The pages in the list's groups, drawn apart by a gap; together, every page in the order of `allCases`.
    static let groups: [[SettingsPage]] = [
        [.general, .appearance, .keymap, .notifications],
        [.terminal, .scratch, .files, .languages],
        [.agents, .flows, .automations, .connections],
        [.git],
        [.machines, .devices, .proxy],
    ]

    package var id: String { rawValue }

    /// Title in the list and over the page.
    package var title: String {
        switch self {
        case .general: "General"
        case .appearance: "Appearance"
        case .terminal: "Terminal"
        case .agents: "Agents"
        case .scratch: "Scratch"
        case .notifications: "Notifications"
        case .flows: "Flows"
        case .automations: "Automations"
        case .connections: "Connections"
        case .machines: "Machines"
        case .devices: "Devices"
        case .proxy: "Proxy"
        case .git: "Workspaces & Git"
        case .files: "Files"
        case .languages: "Languages"
        case .keymap: "Keymap"
        }
    }

    var icon: Icon {
        switch self {
        case .general: .sliders
        case .appearance: .typeface
        case .terminal: .terminal
        case .agents: .asterisk
        case .scratch: .scratch
        case .notifications: .bell
        case .flows: .flow
        case .automations: .schedule
        case .connections: .plug
        case .machines: .server
        case .devices: .phone
        case .proxy: .globe
        case .git: .branch
        case .files: .folder
        case .languages: .code
        case .keymap: .keyboard
        }
    }
}

package struct SettingsAppActions {
    /// Install in terminal: types a command in the frontmost project window and returns that
    /// project's name; `nil` when no project is open.
    package var installInTerminal: (String) -> String?
    /// Brings the pane of the last Install in terminal to the front.
    package var showInstallPane: () -> Void
    /// Plays a notification sound once, as Settings › Notifications does when one is picked.
    package var playSound: (NotificationSound) -> Void

    var remedy: (AgentRemedy, AgentKind) -> Void

    package init(
        installInTerminal: @escaping (String) -> String?,
        showInstallPane: @escaping () -> Void,
        playSound: @escaping (NotificationSound) -> Void,
        remedy: @escaping (AgentRemedy, AgentKind) -> Void
    ) {
        self.installInTerminal = installInTerminal
        self.showInstallPane = showInstallPane
        self.playSound = playSound
        self.remedy = remedy
    }
}

/// State of the Settings window: page, search, open dropdown, the shortcut being recorded.
@Observable
package final class SettingsModel {
    // swiftlint:disable:previous ui_logic_whole_store - the pages of every area's settings read it
    package var page: SettingsPage = .general
    /// This Mac and the servers, for Settings › Machines; without them the page is not listed.
    package var machines: MachinesModel?
    /// The agents' proxy, for Settings › Proxy and the Proxy row of Machines; without it the page is not listed.
    package var agentProxy: (any AgentProxyEditing)?
    package var devices: DevicesStore
    /// What Settings › Proxy shows: the machine picked, the fields typed.
    package let proxyPage = ProxyPageState()
    /// Why this Mac is kept awake now, for the line under Keep this Mac awake; `nil` until this Mac's host told.
    package var awake: AwakeNow?
    /// Where the connections go: the line under Settings › Connections' description; `nil` shows none.
    package var connectionsSync: ConnectionsSyncFacts?
    /// The sign-ins of Settings › Connections in place of the app's, for a harness; `nil` shows the app's.
    package var connectionSignIns: (any ConnectionSignInsEditing)?
    /// Looks at a path on a server as an SSH connection's key there; `nil` takes any path.
    @ObservationIgnored package weak var machineKeys: (any MachineKeyChecking)?
    /// Choose… of Key on <machine>: the picker of that server's files; `nil` shows no Choose….
    @ObservationIgnored package weak var machineFiles: (any MachineFilePicking)?
    /// The machines automations run on: Where to run, the labels in the tree, Move; `nil` keeps them on this Mac.
    package var automationMachines: AutomationMachines?
    /// Text in the search field over the page list.
    package var query = "" {
        didSet { followSearch() }
    }
    /// The rows that match `query`; every row without a search.
    private(set) var results: [SettingsEntry]
    /// Every searchable row.
    @ObservationIgnored private let catalog: [SettingsEntry]
    /// Text in the search field over the shortcuts.
    var keymapQuery = ""
    /// The dropdown that is open, by row id.
    package var openMenu: String?
    /// The window the pages are in.
    @ObservationIgnored weak var window: NSWindow?
    /// The command waiting for its new shortcut.
    package var recording: String? {
        get { keyRecording.command }
        set {
            keyRecording.command = newValue
            if newValue != nil { keySearch.stop() }
        }
    }
    /// The taken shortcut the recording row shows, with Replace.
    var keyConflict: KeyConflict? { keyRecording.conflict }
    private var keyRecording = KeyRecording()
    /// The search over the shortcuts by pressing them.
    private(set) var keySearch = KeySearch()
    /// Where each agent's program is, once looked up.
    var programs: [AgentKind: AgentCheck] { app.agentPrograms.checks }

    @ObservationIgnored let app: AppStore
    @ObservationIgnored let updates: AppUpdates
    /// Where the settings are saved, for the status bar.
    @ObservationIgnored let settingsPath: String
    @ObservationIgnored let monospacedFonts: [String]
    /// The shells Settings › Terminal offers besides the login shell.
    @ObservationIgnored package var shells: [String] = []
    /// The login shell from the environment.
    @ObservationIgnored let loginShell: String
    /// Settings › Languages.
    @ObservationIgnored package let languages: LanguageServersStore
    @ObservationIgnored private let actions: SettingsAppActions
    /// The `flows/` folder, for Reveal in Finder on Settings › Flows.
    @ObservationIgnored package var flowsFolder: URL?
    /// The `automations/` folder, for the status bar of Settings › Automations.
    @ObservationIgnored package var automationsFolder: URL?
    #if DEBUG
        /// The status bar's path as a picture for the website shows it, the files staying where they are; `nil` shows
        /// it as is.
        @ObservationIgnored package var shownPath: ((String) -> String)?
    #endif
    /// What Settings › Flows shows: the flow, the open line, the dialogs.
    package let flowsPage: FlowsPageState
    /// What Settings › Connections shows: the connection picked, what was typed, the dialogs.
    package let connectionsPage = ConnectionsPageState()
    /// What the pointer does on Settings › Connections: the menu it opened, the row it drags.
    let connectionsPointer = ConnectionsPagePointer()
    /// What Settings › Automations shows: the selection, the section, the files read.
    package let automationsPage = AutomationsPageState()

    private static let log = DrakkarLog(.editor)

    /// Creates the model.
    ///
    /// - Parameters:
    ///   - app: Settings are read from and saved through it.
    ///   - updates: The app's updates, for Settings › General.
    ///   - languages: The language servers, for Settings › Languages.
    ///   - settingsPath: The settings file, shown at the bottom.
    ///   - actions: What the window asks of the rest of the app.
    package init(
        app: AppStore,
        updates: AppUpdates,
        languages: LanguageServersStore,
        settingsPath: String,
        actions: SettingsAppActions
    ) {
        self.app = app
        self.actions = actions
        agentProxy = app.agentProxy
        devices = app.devices
        flowsPage = FlowsPageState(reservedNames: app.flows.reservedNames)
        catalog = SettingsCatalog.entries(flowAgents: app.flows.agents)
        results = catalog
        self.updates = updates
        self.languages = languages
        self.settingsPath = settingsPath
        loginShell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let families = Set(
            NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask)?.compactMap {
                // swiftlint:disable:next font_mixed_by_hand - lists the fonts the user can pick
                NSFont(name: $0, size: DesignTokens.Text.body.size)?.familyName
            } ?? []
        )
        // Fonts whose names start with a dot are the system's private ones.
        let others = families.filter { !$0.hasPrefix(".") && $0 != DesignTokens.Font.mono }.sorted()
        monospacedFonts = [DesignTokens.Font.mono] + others
        // Undo of a deletion comes from its notice, whether Settings is open or not.
        app.flows.deletions.delegate = flowsPage
    }

    var settings: Settings { app.settings }

    func showAutomation(_ request: AutomationShowRequest) {
        automationsPage.show(request, in: app.automations)
    }

    /// Changes the settings and saves them; every listener gets them at once.
    func update(_ change: (inout Settings) -> Void) {
        var updated = app.settings
        change(&updated)
        guard updated != app.settings else { return }
        app.appSettings.saveSoon(updated)
    }

    /// Looks up the agents' programs again, for the Agents page.
    func checkAgents() {
        Task { await app.agentPrograms.refresh(.full) }
    }

    func pickMainAgent(_ agent: AgentKind) {
        update { $0.chosenMainAgent = agent }
        Task { await app.agentPrograms.check(agent, .full) }
    }

    var hasOpenProject: Bool { app.appWindows.projects.contains { !$0.tabStore.isServerPlace } }

    func run(_ remedy: AgentRemedy, of agent: AgentKind) { actions.remedy(remedy, agent) }

    /// Shows or hides a part of the agents' usage in the window.
    func toggle(_ part: StatusBarPart) {
        update { $0.statusBarParts[part].toggle() }
    }

    /// Uses the program the user picked for the agent, or the one on `PATH` for `nil`.
    func useAgent(_ agent: AgentKind, at path: String?) {
        if path == nil {
            var updated = app.settings
            updated.agentPaths[agent] = nil
            app.appSettings.saveSoon(updated)
        }
        Task {
            if let path { await app.useAgent(agent, at: path) } else { await app.retryUnready(agent) }
        }
    }

    // MARK: - Notifications

    /// Gives notifications of `category` the sound and plays it once, so the user hears what they picked.
    func useSound(_ sound: NotificationSound, for category: NoticeCategory) {
        update { $0.notifications[category].sound = sound }
        play(sound)
    }

    func play(_ sound: NotificationSound) {
        actions.playSound(sound)
    }

    /// Adds the user's sound file to the choices of every category and gives it to `category`.
    func useSoundFile(at path: String, for category: NoticeCategory) {
        let sound = NotificationSound.file(path)
        // One change: the settings saved by a first one are not read back before a second.
        update { settings in
            if !settings.notifications.soundFiles.contains(path) { settings.notifications.soundFiles.append(path) }
            settings.notifications[category].sound = sound
        }
        play(sound)
    }

    // MARK: - Search

    /// Pages in the list: all of them, or the ones with a match while searching.
    var visiblePages: [SettingsPage] {
        visibleGroups.flatMap(\.self)
    }

    /// The list's groups of ``visiblePages``; a group with no page shown is left out.
    var visibleGroups: [[SettingsPage]] {
        SettingsPage.groups.map { $0.filter(isVisible) }.filter { !$0.isEmpty }
    }

    private func isVisible(_ page: SettingsPage) -> Bool {
        (page != .machines || machines != nil) && (page != .proxy || agentProxy != nil)
            && results.contains { $0.page == page }
    }

    /// Matches on `page` while searching, `nil` without a search.
    func matchCount(on page: SettingsPage) -> Int? {
        guard isSearching else { return nil }
        return results.count { $0.page == page }
    }

    var isSearching: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// True while searching finds nothing on any page.
    var hasNoMatch: Bool {
        isSearching && results.isEmpty
    }

    /// True when the row matches the search, to highlight it.
    func isHighlighted(_ id: String) -> Bool {
        isSearching && results.contains { $0.id == id }
    }

    func isHighlighted(_ key: SettingsKey) -> Bool {
        isHighlighted(key.rawValue)
    }

    /// The first matching row of the page shown, to scroll to; `nil` without a search.
    var firstMatchOnPage: String? {
        guard isSearching else { return nil }
        return results.first { $0.page == page }?.id
    }

    /// Finds the rows for the new query and shows a page with matches when the one shown has none.
    private func followSearch() {
        results = SettingsCatalog.matches(query, in: catalog)
        let shown = SettingsCatalog.page(for: results, current: page)
        if shown != page { show(shown) }
    }

    /// Opens Settings › Proxy with the server named `server` picked, This Mac for `nil`, as Change… of a server's
    /// proxy does.
    package func showProxy(of server: String?) {
        proxyPage.selected = server
        show(.proxy)
    }

    /// Switches the page and closes what was open on the old one.
    func show(_ page: SettingsPage) {
        if self.page == .proxy, page != .proxy { proxyPage.left() }
        if self.page == .devices, page != .devices { devices.leave() }
        self.page = page
        if page == .devices { devices.open() }
        openMenu = nil
        stopKeyRecording()
        languages.installing = nil
    }

    // MARK: - Languages

    /// True while a project window is open: Install in terminal needs a project to type in.
    var canInstallInTerminal: Bool {
        app.appWindows.hasProjectWindow
    }

    /// Types the install command of a missing server in the frontmost project, not run.
    func installInTerminal(_ listing: LanguageServerListing) {
        guard let command = listing.installCommand, let project = actions.installInTerminal(command) else { return }
        languages.installing = LanguageServersStore.InstallNote(language: listing.language, project: project)
    }

    func showInstallPane() {
        actions.showInstallPane()
    }

    /// Opens the user's `lsp.json` in the default editor, creating it with an empty list first; a file that could
    /// not be created is told in the window.
    func openUserConfig() {
        Task {
            let url: URL
            do {
                url = try await languages.prepareUserConfig()
            } catch {
                Self.log.error("lsp.json not created", error: error)
                let message = NoticeMessage(
                    .error,
                    title: "Couldn’t create lsp.json",
                    detail: ErrorText.of(error)
                )
                NoticeStack.of(window)?.post(.message(message), category: nil)
                return
            }
            if !NSWorkspace.shared.open(url) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
    }

    private var flowsFooterPath: String {
        guard let folder = flowsFolder.map({ PathKey.tilde(PathKey.standard($0), home: .homeDirectory) }) else {
            return ""
        }
        let base = folder.hasSuffix("/") ? folder : folder + "/"
        guard let flow = flowsPage.flow.flatMap(app.flows.flow(_:)) ?? app.flows.defaultFlow else { return base }
        let file = flowsPage.openLine.flatMap(flow.line(_:))?.place.mainPath ?? ""
        return "\(base)\(flow.slug)/\(file)"
    }

    /// The status bar's path: `lsp.json` on Languages, the file of the selected line on Flows, the settings
    /// file elsewhere.
    var footerPath: String {
        let path =
            switch page {
            case .languages: PathKey.tilde(PathKey.plain(languages.userConfigPath), home: .homeDirectory)
            case .flows: flowsFooterPath
            case .connections: (settingsPath as NSString).deletingLastPathComponent + "/connections.json"
            case .machines: (settingsPath as NSString).deletingLastPathComponent + "/machines.json"
            case .devices: (settingsPath as NSString).deletingLastPathComponent + "/devices.json"
            case .automations: automationsFooterPath
            default: settingsPath
            }
        #if DEBUG
            return shownPath?(path) ?? path
        #else
            return path
        #endif
    }

    // MARK: - Shortcuts

    /// The commands of the Keymap list that match its search: by the keys pressed, else by name or shortcut.
    var keymapCommands: [KeyCommand] {
        if let pressed = keySearch.shortcut {
            return KeySearch.commands(using: pressed, in: settings.keymap, fixed: Keymap.menuFixedKeys)
        }
        let needle = keymapQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return Keymap.commands }
        let shortcuts = keyShortcuts
        return Keymap.commands.filter { command in
            command.name.localizedCaseInsensitiveContains(needle)
                || (shortcuts[command.id]?.text ?? "").localizedCaseInsensitiveContains(needle)
        }
    }

    /// What is recording key presses on the Keymap page, `nil` when nothing is.
    var keyRecordingTarget: KeyRecordingTarget? {
        if let recording { return .row(recording) }
        return keySearch.isRecording ? .search : nil
    }

    /// The keys the Keymap list is filtered by, as the commands that use them show them.
    var keySearchKeys: String? {
        keySearch.shortcut.map { KeySearch.shown($0, in: settings.keymap, fixed: Keymap.menuFixedKeys).text }
    }

    /// The line under the list filtered by keys: a menu key that uses them, or that nothing does.
    var keySearchNote: String? {
        keySearch.shortcut.flatMap { KeySearch.note(for: $0, in: settings.keymap, fixed: Keymap.menuFixedKeys) }
    }

    /// The keyboard button: starts the search by keys, or stops it when it is recording.
    func toggleKeySearch() {
        if keySearch.isRecording {
            keySearch.stop()
        } else {
            keyRecording.command = nil
            keySearch.start()
        }
    }

    /// Handles a key pressed while the search by keys is recording; the keys take over from the text.
    func recordKeySearch(_ key: RecordedKey) {
        if keySearch.record(key) { keymapQuery = "" }
    }

    /// Filters the list by `shortcut`, as pressing it does.
    package func pressInKeySearch(_ shortcut: Shortcut) {
        recordKeySearch(.shortcut(shortcut))
    }

    /// Removes the filter by keys.
    func clearKeySearch() {
        keySearch.clear()
    }

    /// Text typed in the Keymap search; it takes over from the keys.
    func typeKeymapQuery(_ text: String) {
        keymapQuery = text
        if !text.isEmpty { keySearch.clear() }
    }

    /// Stops recording, of a row or of the search, and keeps the filter.
    func stopKeyRecording() {
        keyRecording.command = nil
        keySearch.stop()
    }

    /// Each command's shortcut as the app menu has it, by command id.
    var keyShortcuts: [String: Shortcut] {
        Keymap.shortcuts(in: settings.keymap, fixed: Keymap.menuFixedKeys)
    }

    /// Handles a key pressed while the row of `command` is recording.
    func record(_ key: RecordedKey, for command: KeyCommand) {
        save(keyRecording.record(key, for: command, in: settings.keymap, fixed: Keymap.menuFixedKeys))
    }

    /// Replace: the command being recorded takes the shortcut, and the command that has it is left without one.
    func replace() {
        save(keyRecording.replace(in: settings.keymap, fixed: Keymap.menuFixedKeys))
    }

    /// Reset to default of a command left without a shortcut.
    func resetToDefault(_ command: KeyCommand) {
        save(keyRecording.resetToDefault(command, in: settings.keymap, fixed: Keymap.menuFixedKeys))
    }

    private func save(_ keymap: [String: String]?) {
        guard let keymap else { return }
        update { $0.keymap = keymap }
    }
}

/// What records key presses on the Keymap page; one thing at a time, since one press goes to one.
enum KeyRecordingTarget: Equatable {
    /// The row of a command, by id.
    case row(String)
    case search
}

/// The search over the Keymap by pressing a shortcut: whether it is recording, and the keys it filters by.
struct KeySearch: Equatable {
    private(set) var isRecording = false
    private(set) var shortcut: Shortcut?

    mutating func start() {
        isRecording = true
    }

    /// Stops recording; the keys pressed stay as the filter.
    mutating func stop() {
        isRecording = false
    }

    mutating func clear() {
        shortcut = nil
    }

    /// Handles a key pressed while recording: a shortcut replaces the last one and recording goes on until Esc.
    ///
    /// - Returns: True when the press filters the list.
    mutating func record(_ key: RecordedKey) -> Bool {
        switch key {
        case .cancel:
            stop()
            return false
        case .confirm: return false
        case .shortcut(let shortcut):
            self.shortcut = shortcut
            return true
        }
    }

    /// Returns the commands that the press of `shortcut` reaches, each where it acts.
    static func commands(using shortcut: Shortcut, in keymap: [String: String], fixed: [FixedKey]) -> [KeyCommand] {
        let shortcuts = Keymap.shortcuts(in: keymap, fixed: fixed)
        return Keymap.commands.filter { shortcuts[$0.id]?.clashes(with: shortcut) == true }
    }

    /// Returns `shortcut` as what uses it writes it, `⌘+` for a press of ⌘= or ⇧⌘+; as pressed when
    /// nothing does.
    static func shown(_ shortcut: Shortcut, in keymap: [String: String], fixed: [FixedKey]) -> Shortcut {
        let shortcuts = Keymap.shortcuts(in: keymap, fixed: fixed)
        return commands(using: shortcut, in: keymap, fixed: fixed).first.flatMap { shortcuts[$0.id] }
            ?? fixed.first { $0.shortcut.clashes(with: shortcut) }?.shortcut
            ?? shortcut
    }

    /// Returns the line under a list filtered by `shortcut`, `nil` when its rows say it all.
    ///
    /// A menu key is not a row of the list, and without this line a used key would read as free.
    static func note(for shortcut: Shortcut, in keymap: [String: String], fixed: [FixedKey]) -> String? {
        let keys = shown(shortcut, in: keymap, fixed: fixed).text
        let isListed = !commands(using: shortcut, in: keymap, fixed: fixed).isEmpty
        if let menuKey = fixed.first(where: { $0.shortcut.clashes(with: shortcut) }) {
            return "\(keys) is \(isListed ? "also " : "")used by \(menuKey.name) and can’t be changed."
        }
        return isListed ? nil : "No command uses \(keys)."
    }
}

/// The Keymap row waiting for new keys and the taken shortcut it shows: what a press there saves.
struct KeyRecording: Equatable {
    /// The id of the command whose row is recording.
    var command: String? {
        didSet { conflict = nil }
    }
    /// The taken shortcut the row shows, with Replace when another command has it.
    private(set) var conflict: KeyConflict?

    /// Handles a key pressed while the row of `command` is recording.
    ///
    /// - Parameters:
    ///   - key: The key pressed.
    ///   - command: The command of the row.
    ///   - keymap: The user's keymap.
    ///   - fixed: The fixed keys of the window's menu.
    /// - Returns: The keymap to save, `nil` when the press saves nothing.
    mutating func record(
        _ key: RecordedKey,
        for command: KeyCommand,
        in keymap: [String: String],
        fixed: [FixedKey]
    ) -> [String: String]? {
        switch key {
        case .cancel:
            self.command = nil
            return nil
        case .confirm: return replace(in: keymap, fixed: fixed)
        case .shortcut(let shortcut): return offer(shortcut, to: command, in: keymap, fixed: fixed)
        }
    }

    /// Gives `command` the shortcut when it is free; otherwise its row names what uses it and waits
    /// for Replace, Esc or other keys.
    ///
    /// - Returns: The keymap to save, `nil` while the shortcut is taken.
    mutating func offer(
        _ shortcut: Shortcut,
        to command: KeyCommand,
        in keymap: [String: String],
        fixed: [FixedKey]
    ) -> [String: String]? {
        guard let owner = Keymap.owner(of: shortcut, for: command, in: keymap, fixed: fixed) else {
            self.command = nil
            return Keymap.assigning(shortcut, to: command, in: keymap)
        }
        if self.command != command.id { self.command = command.id }
        conflict = KeyConflict(shortcut: shortcut, owner: owner)
        return nil
    }

    /// Replace: the command being recorded takes the shortcut from what has it now.
    ///
    /// The settings may have changed on disk since the row named the owner, so it is asked again: a
    /// shortcut that is free now is just saved, and one a fixed key has now cannot be taken.
    ///
    /// - Returns: The keymap to save, `nil` when there is nothing to replace.
    mutating func replace(in keymap: [String: String], fixed: [FixedKey]) -> [String: String]? {
        guard let shortcut = conflict?.shortcut, let command = Keymap.commands.first(where: { $0.id == self.command })
        else { return nil }
        switch Keymap.owner(of: shortcut, for: command, in: keymap, fixed: fixed) {
        case .fixed(let name):
            conflict = KeyConflict(shortcut: shortcut, owner: .fixed(name))
            return nil
        case .command(let owner):
            self.command = nil
            return Keymap.assigning(shortcut, to: command, in: keymap, takingFrom: owner)
        case nil:
            self.command = nil
            return Keymap.assigning(shortcut, to: command, in: keymap)
        }
    }

    /// Reset to default of a command left without a shortcut: its default is offered as if pressed.
    ///
    /// - Returns: The keymap to save, `nil` while the default is taken.
    mutating func resetToDefault(
        _ command: KeyCommand,
        in keymap: [String: String],
        fixed: [FixedKey]
    ) -> [String: String]? {
        guard let shortcut = Shortcut(command.defaultKeys) else { return nil }
        return offer(shortcut, to: command, in: keymap, fixed: fixed)
    }
}

/// A key pressed while a Keymap row or the search by keys is recording.
enum RecordedKey {
    case shortcut(Shortcut)
    /// ↵: Replace when the shortcut is taken.
    case confirm
    /// Esc: stop recording, keeping the old shortcut or the keys pressed.
    case cancel
}

/// A shortcut the row being recorded asked for while something else uses it.
struct KeyConflict: Equatable {
    var shortcut: Shortcut
    var owner: KeyOwner
}
