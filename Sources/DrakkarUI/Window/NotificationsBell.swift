import AppKit
import DrakkarCore
import DrakkarState

/// The bell of the title bar with the history of notices: orange while something went missed, red while a problem is
/// unsolved, crossed out while the sounds are muted.
package final class NotificationsBell: ChromeButton {
    package static let muteIdentifier = "muteSounds"
    private let store: AppStore
    private let hooks: WindowHooks
    private var loop: ObservationLoop?
    /// The history popover while it is open.
    private weak var history: NoticeHistoryMenu?
    /// Names the problems and makes the history's rows when the window has no stack of notices.
    private lazy var ownPresenter = NoticePresenter(store: store, hooks: hooks, window: window)

    init(store: AppStore, hooks: WindowHooks) {
        self.store = store
        self.hooks = hooks
        super.init(icon: .bell, style: .toolbar)
        iconSize = TitleBarMetrics.bellIcon
        setAccessibilityLabel("Notifications")
        setAccessibilityIdentifier(TitleBarView.bellIdentifier)
        onPress = { [weak self] in self?.toggleHistory() }
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    private var presenter: NoticePresenter {
        NoticeStack.of(window)?.presenter ?? ownPresenter
    }

    /// No number on the bell: the tooltip and the spoken value give the missed count, and the tooltip names the
    /// problems.
    private func render() {
        let center = store.noticeCenter
        let machineBell = hooks.machineBell
        let missed = center.missedCount + (machineBell?.missed ?? 0)
        let problems = center.problems
        let shownIcon = center.isMuted ? Icon.bellOff : .bell
        if icon != shownIcon { icon = shownIcon }
        let missedText = missed > 0 ? "\(missed) missed" : nil
        setAccessibilityValue(missedText)
        if !problems.isEmpty || machineBell?.hasProblem == true {
            textColor = Theme.Color.statusError
            hoverTextColor = nil
        } else if missed > 0 {
            textColor = Theme.Color.accentText
            hoverTextColor = nil
        } else {
            textColor = nil
            hoverTextColor = Theme.Color.textPrimary
        }
        let presenter = self.presenter
        let titles = problems.map { presenter.face(of: $0).title } + (machineBell?.problemTitles ?? [])
        let states = [missedText, center.isMuted ? "sounds off" : nil].compactMap(\.self)
        let name = (["Notifications"] + states + titles).joined(separator: " · ")
        toolTip = Keymap.tip(name, command: "showNotifications", in: store.settings.keymap)
    }

    /// Opens the history of notices under the bell; an open one stays.
    func showHistory() {
        guard history == nil, let window else { return }
        let hooks = hooks
        let menu = NoticeHistoryMenu(store: store, presenter: presenter, bell: hooks.machineBell) {
            hooks.perform(.openSettings(page: "machines"))
        }
        history = menu
        isOn = true
        menu.show(in: window, anchor: convert(bounds, to: nil)) { [weak self] in
            self?.history = nil
            self?.isOn = false
        }
    }

    private func toggleHistory() {
        if let history { history.close() } else { showHistory() }
    }
}
