import AppKit
import DrakkarCore
import SwiftUI

/// Settings › Keymap: the keyboard layout switch and the searchable list of shortcuts.
///
/// A click on a row waits for the new keys; Esc keeps the old ones. Keys another command of the same
/// scope uses are not taken at once: the row names that command, and ↵ or Replace takes them over.
/// The keyboard button by the search waits for keys too, and each press filters the list by them.
struct KeymapPage: View {
    @Bindable var model: SettingsModel
    @State private var recorder = ShortcutRecorder()
    @FocusState private var searchFocused: Bool
    @State private var isKeyButtonHovered = false
    @State private var isClearHovered = false
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s24) {
            HStack(alignment: .top, spacing: DesignTokens.Space.s16) {
                Text(SettingsKey.layout.entry.label)
                    .font(fonts.body)
                    .foregroundStyle(Theme.Color.textBody.color)
                    .background(model.isHighlighted(.layout) ? Theme.Color.searchMatch.color : Color.clear)
                    .padding(.top, SettingsMetrics.labelTop)
                    .frame(width: SettingsMetrics.labelWidth, alignment: .leading)
                VStack(alignment: .leading, spacing: DesignTokens.Space.s6) {
                    SettingsSwitch(
                        text: "Shortcuts follow the key, not the letter",
                        isOn: model.settings.shortcutsFollowKeyPosition
                    ) {
                        let follow = !model.settings.shortcutsFollowKeyPosition
                        model.update { $0.shortcutsFollowKeyPosition = follow }
                    }
                    Text("With Russian or another non-Latin layout on, ⌘W, ⌘D and ⌃C still work.")
                        .font(fonts.small)
                        .foregroundStyle(Theme.Color.textMuted.color)
                        .padding(.leading, SettingsMetrics.switchHintIndent)
                }
            }
            .id(SettingsKey.layout.rawValue)
            VStack(alignment: .leading, spacing: DesignTokens.Space.s8) {
                HStack(spacing: DesignTokens.Space.s8) {
                    searchField
                    keySearchButton
                }
                list
            }
        }
        .onChange(of: model.keyRecordingTarget) { old, target in
            switch target {
            case .row(let id):
                guard let command = Keymap.commands.first(where: { $0.id == id }) else { return recorder.stop() }
                recorder.start { model.record($0, for: command) }
            case .search:
                recorder.start { model.recordKeySearch($0) }
            case nil:
                recorder.stop()
                // The next Esc, in the field, removes the filter.
                if old == .search { searchFocused = true }
            }
        }
        .onDisappear {
            recorder.stop()
            model.stopKeyRecording()
        }
    }

    /// The search field: text as usual; while recording what to press or the keys pressed, and the keys
    /// pressed with × once recording stops.
    private var searchField: some View {
        let isRecording = model.keySearch.isRecording
        let keys = model.keySearchKeys
        return HStack(spacing: DesignTokens.Space.s8) {
            SettingsIcon(data: Icon.search.pathData)
                .icon(
                    size: SettingsMetrics.searchIcon,
                    color: Theme.Color.textMuted.color,
                    lineWidth: Icon.search.strokeWidth
                )
            if let keys {
                Text(keys).font(fonts.mono).foregroundStyle(Theme.Color.textPrimary.color)
            } else if isRecording {
                Text("Press a shortcut…").font(fonts.small).foregroundStyle(Theme.Color.statusWaiting.color)
            }
            // Stays in the view tree while recording: focus can only go to a field that is already there.
            TextField(
                "",
                text: Binding(get: { model.keymapQuery }, set: { model.typeKeymapQuery($0) }),
                prompt: keys == nil
                    ? Text("Search actions or shortcuts").foregroundStyle(Theme.Color.textMuted.color)
                    : nil
            )
            .textFieldStyle(.plain)
            .font(fonts.field)
            .foregroundStyle(Theme.Color.textPrimary.color)
            .focused($searchFocused)
            .onExitCommand {
                if model.keySearch.shortcut != nil {
                    model.clearKeySearch()
                } else if model.keymapQuery.isEmpty {
                    searchFocused = false
                } else {
                    model.typeKeymapQuery("")
                }
            }
            .frame(width: isRecording ? 0 : nil)
            .opacity(isRecording ? 0 : 1)
            if isRecording {
                Spacer(minLength: 0)
                Text(keys == nil ? "Esc cancel" : "Esc close")
                    .font(fonts.monoSmall)
                    .foregroundStyle(Theme.Color.textBody.color)
            } else if keys != nil {
                clearKeysButton
            }
        }
        .lineLimit(1)
        .padding(.horizontal, DesignTokens.Space.s8)
        .frame(height: SettingsMetrics.searchHeight)
        .modifier(SettingsFieldBackground(highlighted: isRecording))
    }

    private var clearKeysButton: some View {
        Button {
            model.clearKeySearch()
            searchFocused = true
        } label: {
            SettingsIcon(data: Icon.close.pathData)
                .icon(
                    size: SettingsMetrics.clearKeysIcon,
                    color: (isClearHovered ? Theme.Color.textPrimary : Theme.Color.textMuted).color,
                    lineWidth: Icon.close.strokeWidth
                )
                .frame(width: SettingsMetrics.clearKeysButton, height: SettingsMetrics.clearKeysButton)
                .contentShape(Rectangle())
        }
        .settingsButtonStyle()
        .onHover { isClearHovered = $0 }
        .help("Clear")
        .accessibilityLabel("Clear")
    }

    /// The button that records a press to search by; the same keyboard as the page's own icon.
    private var keySearchButton: some View {
        let isRecording = model.keySearch.isRecording
        return Button {
            model.toggleKeySearch()
        } label: {
            SettingsIcon(data: SettingsPage.keymap.icon)
                .icon(
                    size: SettingsMetrics.keySearchIcon,
                    color: (isRecording || isKeyButtonHovered ? Theme.Color.textPrimary : Theme.Color.textMuted).color
                )
                .frame(width: SettingsMetrics.searchHeight, height: SettingsMetrics.searchHeight)
                .modifier(SettingsFieldBackground(highlighted: isRecording))
                .contentShape(Rectangle())
        }
        .settingsButtonStyle()
        .onHover { isKeyButtonHovered = $0 }
        .help("Find by shortcut")
        .accessibilityLabel("Find by shortcut")
    }

    private var list: some View {
        let commands = model.keymapCommands
        let shortcuts = model.keyShortcuts
        let groups = commands.reduce(into: [String]()) { if !$0.contains($1.group) { $0.append($1.group) } }
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(groups, id: \.self) { group in
                Text(group)
                    .font(fonts.caps)
                    .tracking(DesignTokens.Text.labelCaps.kern)
                    .foregroundStyle(Theme.Color.textMuted.color)
                    .padding(.horizontal, DesignTokens.Space.s10)
                    .frame(height: SettingsMetrics.keyGroupHeight)
                ForEach(commands.filter { $0.group == group }) { command in
                    row(command, shortcut: shortcuts[command.id])
                }
            }
            if let note = model.keySearchNote ?? (commands.isEmpty ? "No shortcut matches." : nil) {
                Text(note)
                    .font(fonts.small)
                    .foregroundStyle(Theme.Color.textMuted.color)
                    .padding(DesignTokens.Space.s10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(DesignTokens.Space.s4)
        .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.md).fill(Theme.Color.surfaceTerminal.color))
        .overlay(RoundedRectangle(cornerRadius: DesignTokens.Radius.md).strokeBorder(Theme.Color.borderDivider.color))
    }

    /// A command's row: its shortcut, or while recording what to press; a taken shortcut names its
    /// owner with Replace, and a command left without a shortcut offers Reset to default.
    private func row(_ command: KeyCommand, shortcut: Shortcut?) -> some View {
        let isRecording = model.recording == command.id
        let conflict = isRecording ? model.keyConflict : nil
        let toggle = { model.recording = isRecording ? nil : command.id }
        return HStack(spacing: DesignTokens.Space.s12) {
            Button(action: toggle) {
                HStack(spacing: DesignTokens.Space.s12) {
                    Text(command.name)
                        .font(fonts.body)
                        .foregroundStyle((isRecording ? Theme.Color.textPrimary : Theme.Color.textBody).color)
                        .background(
                            model.isHighlighted("key." + command.id) ? Theme.Color.searchMatch.color : Color.clear
                        )
                    Spacer(minLength: 0)
                    if let conflict {
                        Text("\(conflict.shortcut.text) is used by \(conflict.owner.name)")
                            .font(fonts.small)
                            .foregroundStyle(Theme.Color.statusWaiting.color)
                    } else if isRecording {
                        Text("Press new shortcut…").font(fonts.small).foregroundStyle(Theme.Color.statusWaiting.color)
                    } else if let shortcut {
                        Text(shortcut.text).font(fonts.mono).foregroundStyle(Theme.Color.textBody.color)
                    } else {
                        Text("no shortcut").font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
                    }
                }
                .lineLimit(1)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .settingsButtonStyle()
            if case .command = conflict?.owner {
                SettingsLink(title: "Replace") { model.replace() }
            } else if !isRecording && shortcut == nil && Shortcut(command.defaultKeys) != nil {
                SettingsLink(title: "Reset to default") { model.resetToDefault(command) }
            }
            if isRecording {
                Button(action: toggle) {
                    Text("Esc keeps \(shortcut?.text ?? "no shortcut")")
                        .font(fonts.monoSmall)
                        .foregroundStyle(Theme.Color.textBody.color)
                        .lineLimit(1)
                }
                .settingsButtonStyle()
            }
        }
        .padding(.horizontal, DesignTokens.Space.s10)
        .frame(height: DesignTokens.Size.control)
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                .fill(isRecording ? Theme.Color.surfaceSelected.color : Color.clear)
        )
        .id("key." + command.id)
    }
}

/// Catches the next key press of the window while a shortcut is being recorded.
@Observable
final class ShortcutRecorder {
    @ObservationIgnored private var monitor: Any?

    /// Passes each shortcut, ↵ and Esc to `pressed` until stopped: the page stops it when recording ends.
    func start(_ pressed: @escaping (RecordedKey) -> Void) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Only keys pressed in Settings; the other windows keep their shortcuts.
            guard event.window?.windowController is SettingsWindowController else { return event }
            if event.keyCode == KeyCode.escape {
                pressed(.cancel)
            } else if let shortcut = Shortcut(event: event) {
                pressed(.shortcut(shortcut))
            } else if KeyCode.returns.contains(event.keyCode) {
                pressed(.confirm)
            }
            // Other plain keys are typing, not a shortcut: keep waiting.
            return nil
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private enum KeyCode {
        static let escape: UInt16 = 53
        /// Return and the keypad's Enter.
        static let returns: Set<UInt16> = [36, 76]
    }
}
