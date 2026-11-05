import DrakkarCore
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
        VStack(spacing: 0) {
            // The caret line's band has the header's colour: on the first line they would run together.
            Theme.Color.borderDivider.color.frame(height: 1)
            editor
        }
            // The key holds the version: a change from outside reads the file again.
            .task(id: "\(key)#\(entry.hash ?? "")") { await ui.loadText(fullPath, in: slug) }
    }

    @ViewBuilder private var editor: some View {
        if let data = state.texts[key] {
            if let text = String(bytes: data, encoding: .utf8), !data.contains(0) {
                FlowCodeEditor(
                    text: isSkillFile ? AutomationSkillFile(text: text).body : text,
                    language: SyntaxLanguage.forPath(path),
                    isEditable: true,
                    placeholder: "",
                    preview: preview
                ) { [ui, slug, fullPath, skill, isSkillFile] saved in
                    if isSkillFile, let skill {
                        ui.changeSkillFile(skill, in: slug) { $0.body = saved }
                    } else {
                        ui.saveText(saved, path: fullPath, in: slug)
                    }
                }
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
