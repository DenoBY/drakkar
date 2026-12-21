import AppKit
import DrakkarCore
import SwiftUI
import UniformTypeIdentifiers

/// Settings › Notifications: for each category, whether it shows in the window and as a macOS banner and
/// what it sounds like; then the Dock badge.
struct NotificationsPage: View {
    @Bindable var model: SettingsModel
    @Environment(\.settingsFonts) private var fonts

    /// The sounds of `/System/Library/Sounds`, offered after None.
    private static let systemSounds = [
        "Basso", "Blow", "Bottle", "Frog", "Funk", "Glass", "Hero", "Morse", "Ping", "Pop", "Purr", "Sosumi",
        "Submarine", "Tink",
    ]
    /// The id of Choose file… in the sound list; no stored sound is empty.
    private static let chooseFileID = ""
    /// The rows from the first list down open theirs over the field, so it stays in the window.
    private static let firstRowOpeningAbove = 3

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s24) {
            table
                // An open sound list covers the Dock badge under the table.
                .zIndex(Self.isSoundMenu(model.openMenu) ? 1 : 0)
            dockBadge
        }
        // The user may have turned notifications on or off in System Settings meanwhile.
        .onAppear { model.app.appNotices.refreshNotificationPermission() }
    }

    private var notifications: NotificationSettings { model.settings.notifications }

    // MARK: - Table

    private var table: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            divider
            ForEach(Array(NoticeCategory.settingsOrder.enumerated()), id: \.element) { index, category in
                row(category, opensAbove: index >= Self.firstRowOpeningAbove)
                    .zIndex(model.openMenu == Self.soundMenu(category) ? 1 : 0)
                divider
            }
        }
        .frame(maxWidth: NoticeTableMetrics.width, alignment: .leading)
    }

    private var header: some View {
        HStack(alignment: .bottom, spacing: 0) {
            Spacer(minLength: 0)
            caps(SettingsWords.inWindow.uppercased()).frame(width: NoticeTableMetrics.switchColumn)
            caps(SettingsWords.macOS.uppercased()).frame(width: NoticeTableMetrics.switchColumn)
            caps(SettingsWords.sound.uppercased())
                .padding(.leading, NoticeTableMetrics.soundLeading)
                .frame(width: NoticeTableMetrics.soundColumn, alignment: .leading)
        }
        .padding(.bottom, DesignTokens.Space.s6)
    }

    private func caps(_ text: String) -> some View {
        Text(text)
            .font(fonts.caps)
            .tracking(DesignTokens.Text.labelCaps.kern)
            .foregroundStyle(Theme.Color.textMuted.color)
    }

    private var divider: some View {
        Theme.Color.borderDivider.color.frame(height: 1)
    }

    private func row(_ category: NoticeCategory, opensAbove: Bool) -> some View {
        let settings = notifications[category]
        let key = SettingsKey.notice(category)
        return HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: DesignTokens.Space.s2) {
                Text(category.settingsTitle)
                    .font(fonts.body)
                    .foregroundStyle(Theme.Color.textBody.color)
                    .background(model.isHighlighted(key) ? Theme.Color.searchMatch.color : Color.clear)
                Text(category.settingsExplanation)
                    .font(fonts.small)
                    .foregroundStyle(Theme.Color.textMuted.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, NoticeTableMetrics.rowPadding)
            .padding(.trailing, DesignTokens.Space.s16)
            .frame(maxWidth: .infinity, alignment: .leading)
            toggle(category, SettingsWords.inWindow, isOn: settings.inWindow) { $0.inWindow.toggle() }
            toggle(category, SettingsWords.macOS, isOn: settings.macOS) { $0.macOS.toggle() }
            sound(category, settings: settings, opensAbove: opensAbove)
        }
        .id(key.rawValue)
    }

    /// The row's sound list, then ▶, which plays the sound picked; ▶ is off with None or the row shown nowhere.
    private func sound(_ category: NoticeCategory, settings: NoticeCategorySettings, opensAbove: Bool) -> some View {
        // A sound plays only with a notification shown somewhere.
        let shown = notifications.isShown(category)
        return HStack(alignment: .top, spacing: NoticeTableMetrics.playGap) {
            SettingsSelect(
                options: soundOptions(selected: settings.sound),
                selected: settings.sound.stored,
                width: NoticeTableMetrics.soundWidth,
                height: NoticeTableMetrics.soundHeight,
                compact: true,
                listAlignsTrailing: true,
                opensAbove: opensAbove,
                isEnabled: shown,
                isOpen: Binding(
                    get: { model.openMenu == Self.soundMenu(category) },
                    set: { model.openMenu = $0 ? Self.soundMenu(category) : nil }
                )
            ) { id in pickSound(id, for: category) }
            .accessibilityLabel("\(category.settingsTitle): \(SettingsWords.sound)")
            SoundPlayButton(isEnabled: shown && settings.sound != .none) { model.play(settings.sound) }
                .accessibilityLabel("\(category.settingsTitle): Play")
        }
        .padding(.top, NoticeTableMetrics.soundTop)
        .padding(.leading, NoticeTableMetrics.soundLeading)
        .frame(width: NoticeTableMetrics.soundColumn, alignment: .leading)
    }

    private func toggle(
        _ category: NoticeCategory,
        _ column: String,
        isOn: Bool,
        change: @escaping (inout NoticeCategorySettings) -> Void
    ) -> some View {
        Button {
            model.update { change(&$0.notifications[category]) }
        } label: {
            SettingsSwitchTrack(isOn: isOn).contentShape(Rectangle())
        }
        .settingsButtonStyle()
        .accessibilityLabel("\(category.settingsTitle): \(column)")
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(isOn ? "on" : "off")
        .padding(.top, NoticeTableMetrics.switchTop)
        .frame(width: NoticeTableMetrics.switchColumn)
    }

    // MARK: - Sound

    private static func soundMenu(_ category: NoticeCategory) -> String {
        "sound." + category.rawValue
    }

    private static func isSoundMenu(_ id: String?) -> Bool {
        NoticeCategory.allCases.contains { soundMenu($0) == id }
    }

    /// None, the macOS sounds, the user's files, Choose file…; a chosen sound missing from those lists is
    /// added to its part, so the field can name it.
    private func soundOptions(selected: NotificationSound) -> [SettingsOption] {
        var system = Self.systemSounds
        if case .system(let name) = selected, !system.contains(name) { system.append(name) }
        var files = notifications.soundFiles
        if case .file(let path) = selected, !files.contains(path) { files.append(path) }
        var options = [SettingsOption(id: NotificationSound.none.stored, label: "None")]
        options += system.map { SettingsOption(id: NotificationSound.system($0).stored, label: $0) }
        options[options.count - 1].isSeparated = true
        options += files.map {
            SettingsOption(id: NotificationSound.file($0).stored, label: ($0 as NSString).lastPathComponent)
        }
        options.append(SettingsOption(id: Self.chooseFileID, label: SettingsWords.chooseFile))
        return options
    }

    private func pickSound(_ id: String, for category: NoticeCategory) {
        if id == Self.chooseFileID {
            chooseSoundFile(for: category)
        } else if let sound = NotificationSound(stored: id) {
            model.useSound(sound, for: category)
        }
    }

    private func chooseSoundFile(for category: NoticeCategory) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.aiff, .wav, .mp3, .mpeg4Audio]
        let current: String? =
            if case .file(let path) = notifications[category].sound { path } else { notifications.soundFiles.last }
        panel.directoryURL = FinderPaths.panelStart(besideFile: current)
        panel.message = "Choose a sound for “\(category.settingsTitle)”"
        panel.prompt = "Use"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in model.useSoundFile(at: url.path(percentEncoded: false), for: category) }
        }
    }

    // MARK: - Dock

    private var dockBadge: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s4) {
            SettingsSwitch(
                text: SettingsKey.dock.switchSentence,
                isOn: model.settings.dockBadge,
                highlighted: model.isHighlighted(.dock)
            ) {
                let shown = !model.settings.dockBadge
                model.update { $0.dockBadge = shown }
            }
            Text(
                "Confirmations of your own actions, such as Copied or Moved to the Trash with Undo, always show in "
                    + "the window."
            )
            .font(fonts.small)
            .foregroundStyle(Theme.Color.textMuted.color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: SettingsMetrics.hintWidth, alignment: .leading)
            .padding(.leading, SettingsMetrics.switchHintIndent)
        }
        .id(SettingsKey.dock.rawValue)
    }
}

/// The table of Settings › Notifications: up to 700 wide, switch columns 84, the sound column 170 with a
/// 128×26 field and a 26×26 ▶ 4 after it; rows 8 points above and under their text, the switches 9 down, the field
/// 3.
private enum NoticeTableMetrics {
    static let width = Scale.length(700)
    static let switchColumn = Scale.length(84)
    static let soundColumn = Scale.length(170)
    static let soundWidth = Scale.length(128)
    static let soundHeight: CGFloat = DesignTokens.Size.s26
    static let playGap: CGFloat = DesignTokens.Space.s4
    static let play: CGFloat = DesignTokens.Size.s26
    static let playIcon = Scale.length(11)
    static let soundLeading: CGFloat = DesignTokens.Space.s2
    static let rowPadding: CGFloat = DesignTokens.Space.s8
    static let switchTop = Scale.length(9)
    static let soundTop: CGFloat = DesignTokens.Space.s3
}

/// ▶ after a row's sound: borderless 26×26, the play mark muted, grey with a fill under the pointer, faint when off.
private struct SoundPlayButton: View {
    var isEnabled: Bool
    var play: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: play) {
            SettingsIcon(data: Icon.play.pathData)
                .fill((isEnabled ? Theme.Color.textMuted : Theme.Color.textFaint).color)
                .frame(width: NoticeTableMetrics.playIcon, height: NoticeTableMetrics.playIcon)
                .frame(width: NoticeTableMetrics.play, height: NoticeTableMetrics.play)
                .background(
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                        .fill(isEnabled && isHovered ? Theme.Color.surfaceSelected.color : .clear)
                )
                .contentShape(Rectangle())
        }
        .settingsButtonStyle(enabled: isEnabled)
        .disabled(!isEnabled)
        .onHover { isHovered = $0 }
        .help(isEnabled ? "Play" : "")
    }
}

extension NoticeCategory {
    /// The categories in the order of the table in Settings › Notifications.
    static let settingsOrder: [NoticeCategory] = [
        .needsYou, .finished, .projectChanged, .terminal, .gitReview, .server, .app,
    ]

    /// The category's name in Settings › Notifications.
    var settingsTitle: String {
        switch self {
        case .needsYou: "An agent needs you"
        case .finished: "An agent finishes or fails"
        case .projectChanged: "An agent changes the project"
        case .terminal: "A program in a terminal"
        case .gitReview: "Git and Review"
        case .server: "A server"
        case .app: "Drakkar"
        }
    }

    /// What the category covers, under its name in Settings › Notifications.
    var settingsExplanation: String {
        switch self {
        case .needsYou:
            "A permission prompt, a question or a usage limit. \(Self.outOfSight)"
        case .finished: "Done or failed, and a workspace setup that failed. \(Self.outOfSight)"
        case .projectChanged: "Workspaces, Backlog, Flows, workspace settings."
        case .terminal: "OSC 9 and 777, the bell, a command that ran over 30\u{00A0}s. \(Self.outOfSight)"
        case .gitReview: "Push, pull, merge and update results; Review actions."
        case .server:
            "Lost or back online, update failed, sign-in expired, a workspace lost, a copy left on another machine."
        case .app: "Hook server, updates, teardown."
        }
    }

    private static let outOfSight = "In the window, only for a tab you are not looking at."
}
