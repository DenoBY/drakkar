import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// The editor of a file of an automation or of one of its skills.
struct AutomationFileEditor: View {
    var model: SettingsModel
    var ui: AutomationsPageUI
    var entry: AutomationEntry
    /// The skill whose file it is, `nil` for the automation's.
    var skill: String?
    /// Its path in the skill or the automation.
    var path: String
    @Environment(\.settingsFonts) private var fonts

    private var state: AutomationsPageState { model.automationsPage }
    private var slug: String { entry.slug }
    private var fullPath: String { AutomationsPage.pathInFolder(path, skill: skill) }
    private var key: String { AutomationsPageState.textKey(slug, fullPath) }
    /// A skill's own file shows its text under the header, which the skill's settings edit.
    private var isSkillFile: Bool { skill != nil && path == AutomationSkillFile.fileName }

    var body: some View {
        editor
            // The key holds the version: a change from outside reads the file again.
            .task(id: "\(key)#\(entry.hash ?? "")") { await ui.loadText(fullPath, in: slug) }
    }

    /// The file as its editor saves it.
    private var file: AutomationEditedFile {
        AutomationEditedFile(slug: slug, path: fullPath, skill: isSkillFile ? skill : nil)
    }

    @ViewBuilder private var editor: some View {
        if let data = state.texts[key] {
            if let text = String(bytes: data, encoding: .utf8), !data.contains(0) {
                FlowCodeEditor(
                    text: isSkillFile ? AutomationSkillFile(text: text).body : text,
                    language: SyntaxLanguage.forPath(path),
                    isEditable: true,
                    placeholder: "",
                    preview: preview,
                    disk: disk
                )
                .id(key)
            } else {
                note(((FlowsPage.unreadable(data) ?? .binary).sentence(name: path, use: "show")) + " · read only")
            }
        } else if let reason = state.unreadable[key] {
            note(reason)
        } else {
            Theme.Color.surfaceTerminal.color
        }
    }

    /// The editor's ties to the file on disk: its saves are checked against it, and the bar shows what was found.
    private var disk: FlowCodeDisk {
        let file = file
        let key = key
        return FlowCodeDisk(
            conflict: state.conflicts[key],
            save: { [ui] text, base in ui.saveText(text, base: base, of: file) },
            edited: { [state] edited in state.note(edited: edited, at: key) },
            takeDisk: { [ui] in ui.takeDiskVersion(of: file) },
            keepMine: { [ui] text in ui.keepMine(text, of: file) },
            close: { [ui] in ui.closeConflicted(file) }
        )
    }

    /// A skill's file finds its files in its own folder and goes no further; an automation's reads all of its folder.
    private var preview: FlowCodePreview? {
        let rows = state.files[slug] ?? []
        return FlowCodePreview.automationFile(
            path,
            key: key,
            files: skill.map { AutomationsPage.skillFiles($0, in: rows).map(\.path) }
                ?? AutomationsPage.linkableFiles(in: rows),
            modes: state.editorModes,
            cycleKeys: Keymap.keys(ofCommand: "markdownPreview", in: model.app.settings.keymap),
            read: { [automations = model.app.automations, skill, slug] file in
                try? await automations.read(AutomationsPage.pathInFolder(file, skill: skill), in: slug)
            },
            openFile: { [model, state, slug, skill] file in
                guard state.openLinkedFile(file, fromSkill: skill, in: slug) else { return }
                model.openMenu = nil
            }
        )
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(fonts.small)
            .foregroundStyle(Theme.Color.textMuted.color)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.Color.surfaceTerminal.color)
    }
}

/// A file of an automation as its editor saves it.
struct AutomationEditedFile: Hashable {
    /// The automation's folder.
    var slug: String
    /// Its path in the folder.
    var path: String
    /// The skill whose `SKILL.md` it is, its editor showing the text under the header; `nil` for a file shown whole.
    var skill: String?

    /// The file's key among ``AutomationsPageState/texts``.
    var key: String { AutomationsPageState.textKey(slug, path) }

    /// The file's name, which its sentences use.
    var name: String { path.split(separator: "/").last.map(String.init) ?? path }
}
