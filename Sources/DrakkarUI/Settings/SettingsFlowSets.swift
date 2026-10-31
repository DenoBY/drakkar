import DrakkarCore
import DrakkarState
import SwiftUI

/// A selected set: its name and About edited in place, On, what it holds, its folder, Delete set.
struct FlowSetPane: View {
    var model: SettingsModel
    var ui: FlowsPageUI
    var flow: Flow
    var set: FlowSet
    @Environment(\.settingsFonts) private var fonts

    private var isSaved: Bool { flow.set(set.id) != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FlowPaneHead(
                model: model,
                icon: Icon.folder.pathData,
                name: set.name,
                namePlaceholder: "Set name",
                about: set.about,
                aboutPlaceholder: "What the set is for, in one line",
                focusesName: ui.renaming == .set(set.id),
                editWithAgent: { ui.editWithAgent(target, in: flow.slug) },
                rename: { name in change { $0.name = name } },
                describe: { about in change { $0.about = about } }
            )
            .onAppear(perform: takeRename)
            .onChange(of: ui.renaming) { _, _ in takeRename() }
            VStack(alignment: .leading, spacing: FlowsSettingsMetrics.propRowGap) {
                FlowPropertyRow(label: "On", caption: nil) {
                    FlowCheckbox(check: set.enabled ? .on : .off) { change { $0.enabled.toggle() } }
                        .disabled(!isSaved)
                    Text(set.enabled ? "Its lines work while the set is on" : "Off: none of its lines work")
                        .font(fonts.field)
                        .foregroundStyle(Theme.Color.textBody.color)
                }
                FlowPropertyRow(label: "Lines", caption: nil) {
                    Text(summary).font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
                }
                FlowPropertyRow(label: "Folder", caption: nil) {
                    Text("\(flow.slug)/\(set.id)/")
                        .font(fonts.monoSmall)
                        .foregroundStyle(Theme.Color.textMuted.color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .padding(FlowsSettingsMetrics.propsInsets)
            FlowProblemLine(model: model, id: FlowProblem.setLine(set.id))
            Spacer(minLength: 0)
            FlowFooter {
                Spacer(minLength: 0)
                FlowDeleteButton(title: "Delete set") { ui.delete(.set(set.id), in: flow.slug) }
            }
        }
    }

    private var target: FlowEditTarget {
        FlowEditTarget(flowName: flow.name, item: .set(id: set.id, name: set.name))
    }

    /// `1 skill · 2 checks`, `Empty`.
    private var summary: String {
        let words = FlowsPage.summary(ofSet: set.id, in: flow)
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    private func change(_ edit: @escaping (inout FlowSet) -> Void) {
        ui.changeSet(set.id, in: flow.slug, edit)
    }

    private func takeRename() {
        guard ui.renaming == .set(set.id) else { return }
        Task { ui.renaming = nil }
    }
}

/// A selected imported plugin, read only: the Allow box while an update waits, On, Source, what it
/// holds, its copy; Update for one from git, and Remove.
struct FlowPluginPane: View {
    var model: SettingsModel
    var ui: FlowsPageUI
    var flow: Flow
    var line: FlowLine
    /// What the copy allowed before holds, while an update waits for Allow.
    @State private var before: FlowPluginContents?
    @Environment(\.settingsFonts) private var fonts

    private var status: FlowPluginStatus? { model.app.flows.pluginStatuses(of: flow)[line.id] }
    private var waitingPlugin: ImportedFlowPlugin? {
        if case .waitingForAllow(let plugin) = status { return plugin }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FlowPaneHead(
                model: model,
                icon: FlowIcon.plugin,
                name: status?.plugin?.contents.name ?? line.title,
                namePlaceholder: "",
                about: "Imported plugin: loads whole, as its source has it; its lines are read only here.",
                aboutPlaceholder: "",
                isReadOnly: true
            )
            if let plugin = waitingPlugin {
                let runs = FlowsPage.pluginRuns(plugin.contents, before: before)
                FlowAllowBox(
                    head: FlowsPage.pluginAllowHead(plugin),
                    runs: runs.runs,
                    when: runs.isNew ? "new since the last version" : nil
                ) {
                    ui.allowPlugin(plugin, line: line.id, in: flow.slug)
                }
            }
            VStack(alignment: .leading, spacing: FlowsSettingsMetrics.propRowGap) {
                FlowPropertyRow(label: "On", caption: nil) {
                    FlowCheckbox(
                        check: waitingPlugin != nil ? .waiting : line.enabled ? .on : .off,
                        waitingHelp: "Allow the update first"
                    ) {
                        ui.change(line.id, in: flow.slug) { $0.enabled.toggle() }
                    }
                    Text(onText).font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
                }
                FlowPropertyRow(label: "Source", caption: sourceCaption) {
                    Text(sourceText ?? "not imported on this Mac")
                        .font(fonts.monoSmall)
                        .foregroundStyle(Theme.Color.textBody.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .textSelection(.enabled)
                }
                FlowPropertyRow(
                    label: "Contents",
                    caption: contentsCaption,
                    captionColor: waitingPlugin != nil ? Theme.Color.statusWaiting : Theme.Color.statusError
                ) {
                    // Without a copy to read, the summary is why, in red, with no line under it.
                    Text(status.map { FlowsPage.pluginSummary($0, dialect: model.app.flows.dialect) } ?? "")
                        .font(fonts.field)
                        .foregroundStyle((status?.plugin == nil ? Theme.Color.statusError : Theme.Color.textBody).color)
                        .help(status.flatMap { FlowsPage.pluginProblem($0, dialect: model.app.flows.dialect) } ?? "")
                }
                if let copy = status?.plugin?.loadedFolder ?? status?.plugin?.currentFolder {
                    FlowPropertyRow(label: "Copy", caption: nil) {
                        Text((copy.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath)
                            .font(fonts.monoSmall)
                            .foregroundStyle(Theme.Color.textMuted.color)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .textSelection(.enabled)
                    }
                }
            }
            .padding(FlowsSettingsMetrics.propsInsets)
            FlowProblemLine(model: model, id: line.id)
            Spacer(minLength: 0)
            FlowFooter {
                if case .plugin(let slug) = line.kind, isGit {
                    FlowBorderedButton {
                        ui.updatePlugin(slug, line: line.id)
                    } label: {
                        Text("Update").font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
                    }
                    .help("Pulls it again from git")
                }
                Spacer(minLength: 0)
                FlowDeleteButton(title: "Remove") { ui.delete(.plugin(line.id), in: flow.slug) }
                    .help("Its copy goes too when no flow loads it")
            }
        }
        .task(id: waitingPlugin?.loadedFolder) {
            before = nil
            guard let folder = waitingPlugin?.loadedFolder else { return }
            before = await model.app.flows.contents(ofCopy: folder)
        }
    }

    private var onText: String {
        if waitingPlugin != nil { return "Allow the update first" }
        return line.enabled ? "Loads in every project on this flow" : "Off: not loaded"
    }

    private var isGit: Bool {
        if case .git = status?.source { return true }
        return false
    }

    /// The repository URL or the folder, as imported; the caption says which.
    private var sourceText: String? {
        switch status?.source {
        case .git(let url): url
        case .folder(let path): FlowPluginSource.shown(path, home: FlowPluginsHome.path)
        case nil: nil
        }
    }

    private var sourceCaption: FlowCaption? {
        let tag = FlowsPage.pluginTag(status)
        let words = isGit ? "\(tag) · Update pulls it again" : tag
        return .words(words)
    }

    private var contentsCaption: FlowCaption? {
        guard status?.plugin != nil else { return nil }
        let text: String? =
            switch status {
            case .waitingForAllow(let plugin):
                plugin.loadedFolder == nil ? "waits for Allow" : "updated · waits for Allow"
            case .clash, .notLoaded, .missing:
                status.map { FlowsPage.pluginDetail($0, dialect: model.app.flows.dialect) }
            case .loads, nil: nil
            }
        return text.map(FlowCaption.words)
    }
}

/// The home folder as plugin sources show it, `~`.
private enum FlowPluginsHome {
    static var path: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        return String(home.dropLast(home.hasSuffix("/") ? 1 : 0))
    }
}

/// A skill, agent or hook of an imported plugin, read only: what it is and when it acts, its file
/// in a read-only editor.
struct FlowPluginItemPane: View {
    var model: SettingsModel
    var flow: Flow
    var line: FlowLine
    var plugin: ImportedFlowPlugin?
    var entry: FlowPluginEntry
    @State private var file: FlowPluginEntryFile?
    @Environment(\.settingsFonts) private var fonts

    private var pluginName: String { plugin?.contents.name ?? line.title }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FlowPaneHead(
                model: model,
                icon: FlowIcon.of(entry),
                name: entry.name,
                namePlaceholder: "",
                about: entry.detail,
                aboutPlaceholder: "",
                isReadOnly: true
            )
            VStack(alignment: .leading, spacing: FlowsSettingsMetrics.propRowGap) {
                FlowPropertyRow(label: "Kind", caption: nil) {
                    Text("\(kindLabel) from \(pluginName)")
                        .font(fonts.field)
                        .foregroundStyle(Theme.Color.textBody.color)
                        .fixedSize()
                    if let file {
                        Text(file.path)
                            .font(fonts.monoSmall)
                            .foregroundStyle(Theme.Color.textMuted.color)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                FlowPropertyRow(
                    label: "When",
                    caption: .technical(
                        FlowsPage.technical(of: entry, plugin: pluginName, dialect: model.app.flows.dialect)
                    )
                ) {
                    Text(FlowsPage.when(of: entry, dialect: model.app.flows.dialect)).font(fonts.field)
                        .foregroundStyle(Theme.Color.textBody.color)
                }
            }
            .padding(FlowsSettingsMetrics.propsInsets)
            HStack(spacing: 0) {
                HStack(spacing: FlowsSettingsMetrics.tabGap) {
                    FlowFileIcon(path: file?.path ?? "SKILL.md")
                    Text(file.map { $0.path.split(separator: "/").last.map(String.init) ?? $0.path } ?? "")
                        .font(fonts.field)
                        .foregroundStyle(Theme.Color.textPrimary.color)
                        .lineLimit(1)
                }
                .padding(.horizontal, FlowsSettingsMetrics.tabPadding)
                .frame(maxHeight: .infinity)
                .background(Theme.Color.surfaceTerminal.color)
                .overlay(alignment: .top) { Theme.Color.accent.color.frame(height: FlowsSettingsMetrics.tabAccent) }
                .overlay(alignment: .trailing) { Theme.Color.borderDivider.color.frame(width: 1) }
                Spacer(minLength: 0)
            }
            .frame(height: FlowsSettingsMetrics.tabsHeight)
            .background(Theme.Color.surfaceSidebar.color)
            .overlay(alignment: .top) { Theme.Color.borderDivider.color.frame(height: 1) }
            .overlay(alignment: .bottom) { Theme.Color.borderDivider.color.frame(height: 1) }
            content
            FlowFooter {
                Text("Read only — edit it in the plugin’s source")
                    .font(fonts.small)
                    .foregroundStyle(Theme.Color.textMuted.color)
                Spacer(minLength: 0)
            }
        }
        // Read again after Update too, which gives the plugin a new copy.
        .task(id: FileSource(entry: entry, folder: folder)) {
            guard let folder else { return }
            file = await model.app.flows.file(of: entry, in: folder)
        }
    }

    /// Where the entry's file is read from.
    private struct FileSource: Equatable {
        var entry: FlowPluginEntry
        var folder: URL?
    }

    private var folder: URL? { plugin?.currentFolder ?? plugin?.loadedFolder }

    private var kindLabel: String {
        switch entry.kind {
        case .skill: "Skill"
        case .role: "Role"
        case .hook: "Hook"
        }
    }

    @ViewBuilder private var content: some View {
        if let file, let text = file.text {
            FlowCodeEditor(text: text, language: SyntaxLanguage.forPath(file.path), isEditable: false, placeholder: "")
            { _ in }
            .id(file.path)
        } else {
            let name = file?.path.split(separator: "/").last.map(String.init) ?? entry.name
            Text(file?.unreadable?.sentence(name: name, use: "show") ?? "\(name) is not in the plugin’s copy")
                .font(fonts.small)
                .foregroundStyle(Theme.Color.textMuted.color)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.Color.surfaceTerminal.color)
        }
    }
}
