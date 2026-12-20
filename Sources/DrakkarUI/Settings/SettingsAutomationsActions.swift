import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import Foundation
import Observation

/// A menu opened at the pointer over a row.
struct AutomationContextMenu: Equatable {
    /// The automation the row belongs to: a right click on a folder selects nothing.
    var slug: String
    var target: AutomationRowTarget
    var point: CGPoint
}

/// What Settings › Automations keeps besides ``AutomationsPageState``: the menu at the pointer; its reads and writes go
/// through ``actions``.
@Observable
final class AutomationsPageUI {
    /// The menu at the pointer, by ``SettingsModel/openMenu``.
    static let contextMenuID = "automations.ctx"
    static let modeMenuID = "automations.mode"

    var contextMenu: AutomationContextMenu?
    @ObservationIgnored let model: SettingsModel
    /// What the page's controls do, writes one after another.
    @ObservationIgnored let actions: AutomationsPageActions

    init(model: SettingsModel) {
        self.model = model
        actions = AutomationsPageActions(
            automations: model.app.automations,
            state: model.automationsPage,
            notices: model.app.noticeCenter
        )
    }

    var automations: AutomationsStore { model.app.automations }
    var state: AutomationsPageState { model.automationsPage }

    /// The row selected.
    var selected: AutomationEntry? {
        state.selection.flatMap { automations.entry(slug: $0.slug) }
    }

    /// Ends typing in a field or the editor, which saves it before what comes next.
    func endEditing() {
        model.window?.makeFirstResponder(nil)
    }

    /// Shows the file or folder at `path` of the automation in Finder.
    func reveal(_ path: String, in entry: AutomationEntry) {
        // A server's folder is not on this Mac: Finder has nothing to show.
        guard model.app.automations.machine(ofRow: entry.slug) == nil else { return }
        model.reveal(path.isEmpty ? entry.folder : entry.folder.appending(path: path))
    }
}

extension SettingsModel {
    /// The status bar's path on Settings › Automations: the selected one's folder, else where they all live.
    var automationsFooterPath: String {
        let selected = automationsPage.selection.flatMap { app.automations.entry(slug: $0.slug) }
        let folder = automationsFolder.map { PathKey.tilde(PathKey.standard($0), home: .homeDirectory) }
        guard let path = selected.map(app.shownFolder(ofAutomation:)) ?? folder else { return "" }
        return path.hasSuffix("/") ? path : path + "/"
    }
}

/// `1 running · Stop all` of the status bar on Settings › Automations.
@MainActor
final class AutomationRunningLinks {
    private let running = ChromeButton(style: .link)
    private let stopAll = ChromeButton("Stop all", style: .link)
    private let dot = TextLabel(" · ", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)

    init() {
        running.textFont = DesignTokens.Text.monoSmall.nsFont
        stopAll.textFont = DesignTokens.Text.monoSmall.nsFont
    }

    /// The views to show now: none unless something runs and the page is shown.
    func views(model: SettingsModel) -> [NSView] {
        let automations = model.app.automations
        let count = automations.running.count
        guard model.page == .automations, count > 0 else { return [] }
        running.title = "\(count) running"
        running.onPress = { [weak automations] in
            automations?.showRunning()
        }
        stopAll.onPress = { [weak model] in
            guard let model else { return }
            Task { await AutomationsPageActions.stopAll(of: model.app.automations, telling: model.automationsPage) }
        }
        return [running, dot, stopAll]
    }
}
