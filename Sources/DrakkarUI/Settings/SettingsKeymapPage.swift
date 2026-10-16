import AppKit
import DrakkarCore
import SwiftUI

/// Settings › Keymap: the keyboard layout switch and the searchable list of shortcuts.
///
/// A click on a row waits for the new keys; Esc keeps the old ones.
struct KeymapPage: View {
    @Bindable var model: SettingsModel
    @State private var recorder = ShortcutRecorder()
    @FocusState private var searchFocused: Bool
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
                SettingsSearchField(
                    text: $model.keymapQuery,
                    placeholder: "Search actions or shortcuts",
                    shortcut: nil,
                    focus: $searchFocused
                )
                list
            }
        }
        .onChange(of: model.recording) { _, id in
            if let id, let command = Keymap.commands.first(where: { $0.id == id }) {
                recorder.start { shortcut in
                    if let shortcut {
                        model.assign(shortcut, to: command)
                    } else {
                        model.recording = nil
                    }
                }
            } else {
                recorder.stop()
            }
        }
        .onDisappear {
            recorder.stop()
            model.recording = nil
        }
    }

    private var list: some View {
        let commands = model.keymapCommands
        let groups = commands.reduce(into: [String]()) { if !$0.contains($1.group) { $0.append($1.group) } }
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(groups, id: \.self) { group in
                Text(group)
                    .font(fonts.caps)
                    .tracking(DesignTokens.Text.labelCaps.size * DesignTokens.Text.labelCaps.tracking)
                    .foregroundStyle(Theme.Color.textMuted.color)
                    .padding(.horizontal, DesignTokens.Space.s10)
                    .frame(height: SettingsMetrics.keyGroupHeight)
                ForEach(commands.filter { $0.group == group }) { command in
                    row(command)
                }
            }
            if commands.isEmpty {
                Text("No shortcut matches.")
                    .font(fonts.small)
                    .foregroundStyle(Theme.Color.textMuted.color)
                    .padding(DesignTokens.Space.s10)
            }
        }
        .padding(DesignTokens.Space.s4)
        .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.md).fill(Theme.Color.surfaceTerminal.color))
        .overlay(RoundedRectangle(cornerRadius: DesignTokens.Radius.md).strokeBorder(Theme.Color.borderDivider.color))
    }

    private func row(_ command: KeyCommand) -> some View {
        let isRecording = model.recording == command.id
        let keys = Keymap.keys(of: command, in: model.settings.keymap)
        return Button {
            model.recording = isRecording ? nil : command.id
        } label: {
            HStack(spacing: DesignTokens.Space.s12) {
                Text(command.name)
                    .font(fonts.body)
                    .foregroundStyle((isRecording ? Theme.Color.textPrimary : Theme.Color.textBody).color)
                    .background(model.isHighlighted("key." + command.id) ? Theme.Color.searchMatch.color : Color.clear)
                Spacer(minLength: 0)
                if isRecording {
                    Text("Press new shortcut…").font(fonts.small).foregroundStyle(Theme.Color.statusWaiting.color)
                    Text("Esc keeps \(keys)").font(fonts.monoSmall).foregroundStyle(Theme.Color.textBody.color)
                } else {
                    Text(keys).font(fonts.mono).foregroundStyle(Theme.Color.textBody.color)
                }
            }
            .padding(.horizontal, DesignTokens.Space.s10)
            .frame(height: DesignTokens.Size.control)
            .background(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                    .fill(isRecording ? Theme.Color.surfaceSelected.color : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .settingsButtonStyle()
        .id("key." + command.id)
    }
}

/// Catches the next key press of the window while a shortcut is being recorded.
@Observable
final class ShortcutRecorder {
    @ObservationIgnored private var monitor: Any?

    /// Waits for keys: `done` gets the shortcut, or `nil` for Esc.
    func start(_ done: @escaping (Shortcut?) -> Void) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Only keys pressed in Settings; the other windows keep their shortcuts.
            guard event.window?.windowController is SettingsWindowController else { return event }
            if event.keyCode == KeyCode.escape {
                self?.stop()
                done(nil)
                return nil
            }
            // Plain keys are typing, not a shortcut: keep waiting.
            guard let shortcut = Shortcut(event: event) else { return nil }
            self?.stop()
            done(shortcut)
            return nil
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private enum KeyCode {
        static let escape: UInt16 = 53
    }
}
