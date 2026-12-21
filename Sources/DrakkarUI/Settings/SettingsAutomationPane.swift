import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// The right of Settings › Automations: the settings of the automation or skill selected or the file open, or the
/// empty text of an empty page.
struct AutomationPane: View {
    var model: SettingsModel
    var ui: AutomationsPageUI

    private var state: AutomationsPageState { model.automationsPage }

    var body: some View {
        Group {
            if let entry = ui.selected, let selection = state.selection {
                if let file = state.openFile {
                    AutomationFilePane(model: model, ui: ui, entry: entry, skill: selection.skill, path: file)
                        .id(selection)
                } else {
                    switch selection {
                    case .automation:
                        AutomationEntryPane(model: model, ui: ui, entry: entry).id(entry.slug)
                    case .skill(_, let name):
                        AutomationSkillPane(model: model, ui: ui, entry: entry, skill: name)
                            .id(AutomationsPageState.skillKey(entry.slug, name))
                    }
                }
            } else if model.app.automations.isLoaded {
                empty
            } else {
                Spacer(minLength: 0)
            }
        }
        .background(Theme.Color.surfaceChrome.color)
    }

    private var empty: some View {
        KitEmptyState(
            title: "No automations yet",
            message:
                "An automation is a folder with a prompt and skills: it runs on a schedule and leaves its result in "
                + "the Inbox.",
            messageWidth: AutomationsMetrics.emptyTextWidth
        )
    }
}

/// The yellow block: what differs from the version last allowed, in its groups, under `Allow` rather than beside it,
/// where long paths would wrap.
struct AutomationAllowBox: View {
    var request: AutomationAllowRequest
    /// The agent that saved what waits; `nil` when anything else changed it.
    var author: AgentChangeAuthor?
    /// The home folder of the machine the automation runs on, which its project's folder is shown under.
    var home: URL?
    var allow: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: AllowBoxMetrics.gap) {
            HStack(alignment: .top, spacing: DesignTokens.Space.s12) {
                AllowBoxHead(text: AutomationsPage.allowHead(request, author: author))
                    .padding(.top, DesignTokens.Space.s4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                KitButton(title: "Allow", style: .primary, action: allow)
            }
            AllowBoxRows(rows: AutomationsPage.allowRows(request, home: home))
            if let author {
                AllowBoxCaption(text: AutomationsPage.authorLine(author, now: .now))
            }
        }
        .padding(AllowBoxMetrics.insets)
        .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.md).fill(Theme.Color.promptFill.color))
        .overlay(RoundedRectangle(cornerRadius: DesignTokens.Radius.md).strokeBorder(Theme.Color.promptBorder.color))
    }
}

/// The first line over an automation's settings: its icon, its name edited in place, `Run now`.
private struct AutomationNameLine: View {
    var model: SettingsModel
    var ui: AutomationsPageUI
    var entry: AutomationEntry
    @Environment(\.settingsFonts) private var fonts

    private var state: AutomationsPageState { model.automationsPage }
    private var automations: AutomationsStore { model.app.automations }
    private var run: AutomationRun? { entry.automation.flatMap { automations.runningRuns(of: $0.id).first } }

    var body: some View {
        HStack(alignment: .fieldCenter, spacing: DesignTokens.Space.s8) {
            SettingsPage.automationIcon
                .icon(size: FlowsSettingsMetrics.kindIcon, color: Theme.Color.textMuted.color)
            nameField
            runButton
        }
    }

    private var nameField: some View {
        FlowInlineField(
            value: entry.displayName,
            placeholder: "Name",
            font: fonts.nsFont(DesignTokens.Text.title),
            color: Theme.Color.textPrimary,
            focusRequest: state.focusesName,
            keyHints: FlowsSettingsMetrics.renameHints,
            problem: { automations.nameProblem($0, renaming: entry.slug) },
            accessibilityName: "Name",
            commit: { ui.actions.rename(entry.slug, to: $0) }
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear(perform: takeFocusRequest)
        .onChange(of: state.focusesName) { _, _ in takeFocusRequest() }
    }

    private func takeFocusRequest() {
        guard state.focusesName else { return }
        Task { state.focusesName = false }
    }

    /// `▶` with the tooltip `Run now`; `■ Stop` in its place while a run goes.
    @ViewBuilder private var runButton: some View {
        if let run {
            SettingsIconButton(icon: .stop, name: "Stop") { ui.actions.stop(run) }
        } else {
            SettingsIconButton(icon: .play, name: "Run now", isEnabled: automations.canRunNow(entry)) {
                ui.actions.runNow(entry)
            }
        }
    }
}

/// An icon button with no frame, named by its tooltip: muted, body-coloured on a selected square under the pointer.
struct SettingsIconButton: View {
    var icon: Icon
    /// The tooltip and what VoiceOver reads.
    var name: String
    var isEnabled = true
    /// The square it fills, hover and clicks.
    var side: CGFloat = DesignTokens.Size.controlSm
    var iconSize: CGFloat = SettingsIconButtonMetrics.icon
    /// Lit as under the pointer, such as while the help it opened is shown.
    var isLit = false
    /// False for a button that shows more than a tooltip would under the pointer, as ⓘ's help.
    var hasTooltip = true
    /// Fills the icon in place of stroking it and keeps it muted under the pointer: ▶ after a sound.
    var isSolid = false
    var action: () -> Void
    @State private var isHovered = false

    private var color: RGBA {
        guard isEnabled else { return Theme.Color.textDisabled }
        return (isHovered || isLit) && !isSolid ? Theme.Color.textBody : Theme.Color.textMuted
    }

    @ViewBuilder private var glyph: some View {
        if isSolid {
            SettingsIcon(data: icon.pathData).fill(color.color).frame(width: iconSize, height: iconSize)
        } else {
            SettingsIcon(data: icon.pathData).icon(size: iconSize, color: color.color, lineWidth: icon.strokeWidth)
        }
    }

    var body: some View {
        Button(action: action) {
            glyph
                .frame(width: side, height: side)
                .background(
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                        .fill((isHovered || isLit) && isEnabled ? Theme.Color.surfaceSelected.color : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .settingsButtonStyle(enabled: isEnabled)
        .disabled(!isEnabled)
        .onHover { isHovered = $0 }
        .help(hasTooltip ? name : "")
        .accessibilityLabel(name)
    }
}

enum SettingsIconButtonMetrics {
    static let icon: CGFloat = 16
}

/// A file open in the place of the settings: its editor from the top of the panel, under only the yellow block while
/// what it belongs to waits and why the last change failed; no name, no status, no sections, no footer, as Delete there
/// would take the automation or skill, not the file.
private struct AutomationFilePane: View {
    var model: SettingsModel
    var ui: AutomationsPageUI
    var entry: AutomationEntry
    /// The skill whose file it is, `nil` for the automation's.
    var skill: String?
    /// Its path in the skill or the automation.
    var path: String

    private var state: AutomationsPageState { model.automationsPage }
    private var automations: AutomationsStore { model.app.automations }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if entry.allowRequest != nil || state.problem != nil {
                VStack(alignment: .leading, spacing: DesignTokens.Space.s8) {
                    if let request = entry.allowRequest {
                        AutomationAllowBox(
                            request: request,
                            author: automations.author(of: entry),
                            home: model.app.home(ofAutomation: entry)
                        ) {
                            ui.actions.allow(entry, shown: request)
                        }
                    }
                    if let problem = state.problem { AutomationProblemLine(text: problem) }
                }
                .padding(FlowsSettingsMetrics.paneHeadInsets)
                // The caret line's band has the colour of what stands here: on the first line they would run together.
                Theme.Color.borderDivider.color.frame(height: 1)
            }
            AutomationFileEditor(model: model, ui: ui, entry: entry, skill: skill, path: path)
        }
    }
}

/// A selected automation: its name and `Run now`, its status and sections, the yellow block while it waits, what the
/// section shows, Delete.
private struct AutomationEntryPane: View {
    var model: SettingsModel
    var ui: AutomationsPageUI
    var entry: AutomationEntry
    @Environment(\.settingsFonts) private var fonts

    private var state: AutomationsPageState { model.automationsPage }
    private var automations: AutomationsStore { model.app.automations }
    private var id: UUID? { entry.automation?.id }
    private var run: AutomationRun? { id.flatMap { automations.runningRuns(of: $0).first } }
    private var missing: [String] { automations.missingConnections(of: entry) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            head
            // A tall Allow box pushes the footer off the bottom, not the name off the top.
            section.zIndex(1)
            FlowFooter {
                Spacer(minLength: 0)
                FlowDeleteButton(title: "Delete") { ui.actions.delete(entry) }
            }
        }
    }

    private var head: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s8) {
            AutomationNameLine(model: model, ui: ui, entry: entry)
            HStack(spacing: DesignTokens.Space.s8) {
                status
                Spacer(minLength: 0)
                if entry.automation != nil { sections }
            }
            if let request = entry.allowRequest {
                AutomationAllowBox(
                    request: request,
                    author: automations.author(of: entry),
                    home: model.app.home(ofAutomation: entry)
                ) {
                    ui.actions.allow(entry, shown: request)
                }
            }
            if let problem = state.problem { AutomationProblemLine(text: problem) }
        }
        .padding(FlowsSettingsMetrics.paneHeadInsets)
    }

    private var rowState: AutomationRowState {
        AutomationsPage.rowState(
            of: entry,
            mode: automations.mode,
            running: run,
            lastRun: id.flatMap { state.runs[$0]?.first },
            stopReason: automations.stopReason(of: entry),
            missingConnections: missing
        )
    }

    private var status: some View {
        let shown = rowState
        return HStack(spacing: DesignTokens.Space.s6) {
            StatusDot(style: shown.dot, size: Metrics.dotMedium, showsHalo: shown.runningSince != nil)
            Text(shown.word)
                .font(fonts.small)
                .foregroundStyle((shown.tone.color ?? Theme.Color.textMuted).color)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(shown.word)
            if let next = nextWords(shown) {
                Text("· next \(next)")
                    .font(fonts.small)
                    .foregroundStyle(Theme.Color.textMuted.color)
                    .lineLimit(1)
            }
        }
    }

    /// The next run beside the status, when ``AutomationsPage/showsNext(of:mode:missingConnections:)``.
    private func nextWords(_ shown: AutomationRowState) -> String? {
        guard AutomationsPage.showsNext(of: entry, mode: automations.mode, missingConnections: missing),
            let automation = entry.automation
        else {
            return nil
        }
        let now = Date()
        if run != nil,
            let firing = automation.schedule.nextFiring(after: now, calendar: .current, timeZone: TimeZone.current),
            firing.timeIntervalSince(now) < AutomationsPage.runLimit
        {
            return "after this run"
        }
        return AutomationsPage.nextRun(of: automation, now: now)
    }

    private var sections: some View {
        let tools = entry.automation?.tools ?? []
        let missingWords = AutomationsPage.missingWords(missing)
        return KitSegmented(
            options: AutomationSection.allCases.map { section in
                let isTools = section == .tools
                return SettingsSegment(
                    id: section.rawValue,
                    label: section.title,
                    hint: isTools ? missingWords : nil,
                    count: isTools ? "\(AutomationsPage.toolRowsOn(in: tools))" : nil,
                    dot: isTools && missingWords != nil ? Theme.Color.statusError : nil
                )
            },
            selected: state.section.rawValue
        ) { id in
            guard let picked = AutomationSection(rawValue: id) else { return }
            state.section = picked
            state.naming = nil
            state.openRun = nil
        }
    }

    @ViewBuilder private var section: some View {
        if let automation = entry.automation {
            switch state.section {
            case .general:
                FlowFieldsPane {
                    AutomationGeneralFields(model: model, ui: ui, entry: entry, automation: automation)
                } note: {
                    EmptyView()
                }
            case .tools:
                ScrollView {
                    AutomationToolsTab(model: model, ui: ui, entry: entry, automation: automation)
                        .chromeScrollers()
                }
                .background(Theme.Color.surfaceTerminal.color)
            case .runs:
                AutomationRunsTab(model: model, ui: ui, entry: entry, id: automation.id)
                    .background(Theme.Color.surfaceTerminal.color)
            }
        } else {
            Theme.Color.surfaceTerminal.color
        }
    }
}

/// The head of a skill's settings: its icon and name, the line about it, the yellow block while it waits, why the last
/// change failed.
private struct AutomationSkillHead: View {
    var model: SettingsModel
    var ui: AutomationsPageUI
    var entry: AutomationEntry
    var skill: String
    var about: String

    private var state: AutomationsPageState { model.automationsPage }

    var body: some View {
        FlowPaneHead(
            icon: FlowIcon.skill,
            name: skill,
            namePlaceholder: "Name",
            about: about,
            aboutPlaceholder: "What it does, in one line",
            focusesName: state.focusesName,
            nameProblem: { ui.actions.skillNameProblem($0, of: skill, in: entry.slug) },
            rename: { ui.actions.renameSkill(skill, to: $0, in: entry.slug) },
            describe: { about in ui.actions.changeSkillFile(skill, in: entry.slug) { $0["about"] = about } }
        )
        .onAppear(perform: takeFocusRequest)
        .onChange(of: state.focusesName) { _, _ in takeFocusRequest() }
        if let request = entry.allowRequest {
            AutomationAllowBox(
                request: request,
                author: model.app.automations.author(of: entry),
                home: model.app.home(ofAutomation: entry)
            ) {
                ui.actions.allow(entry, shown: request)
            }
            .padding(FlowsSettingsMetrics.allowMargins)
        }
        if let problem = state.problem {
            AutomationProblemLine(text: problem)
                .padding(.horizontal, FlowsSettingsMetrics.propsInsets.leading)
                .padding(.bottom, DesignTokens.Space.s8)
        }
    }

    private func takeFocusRequest() {
        guard state.focusesName else { return }
        Task { state.focusesName = false }
    }
}

/// A selected skill, as a skill's panel on Flows: icon and name, the line about it, Kind, Loads when; its text is the
/// file `SKILL.md` in the tree.
private struct AutomationSkillPane: View {
    var model: SettingsModel
    var ui: AutomationsPageUI
    var entry: AutomationEntry
    var skill: String
    @Environment(\.settingsFonts) private var fonts

    private var state: AutomationsPageState { model.automationsPage }
    private var path: String { AutomationsPage.pathInFolder(AutomationSkillFile.fileName, skill: skill) }
    private var file: AutomationSkillFile {
        let key = AutomationsPageState.textKey(entry.slug, path)
        return AutomationSkillFile(text: state.texts[key].flatMap { String(bytes: $0, encoding: .utf8) } ?? "")
    }
    /// The key that reads `SKILL.md` again when the folder changes.
    private var loadKey: String { "\(path)#\(entry.hash ?? "")" }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AutomationSkillHead(model: model, ui: ui, entry: entry, skill: skill, about: file["about"])
            FlowFieldsPane {
                VStack(alignment: .leading, spacing: FlowsSettingsMetrics.propRowGap) {
                    FlowPropertyRow(label: "Kind") {
                        Text("Skill").font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
                        Text("\(skill)/").font(fonts.monoSmall).foregroundStyle(Theme.Color.textMuted.color)
                    }
                    FlowPropertyRow(label: "Loads when") {
                        let placeholder = "When the agent should load the skill"
                        FlowTextBox(value: file["description"], placeholder: placeholder) { text in
                            let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
                            ui.actions.changeSkillFile(skill, in: entry.slug) { $0["description"] = line }
                        }
                        .accessibilityLabel("Loads when")
                    }
                }
                .padding(FlowsSettingsMetrics.propsInsets)
            } note: {
                EmptyView()
            }
            .zIndex(1)
            FlowFooter {
                Spacer(minLength: 0)
                FlowDeleteButton(title: "Delete skill") { ui.actions.deleteSkill(skill, in: entry.slug) }
            }
        }
        .task(id: loadKey) { await ui.actions.loadText(path, in: entry.slug) }
    }
}

/// Why the last change of the panel failed.
struct AutomationProblemLine: View {
    var text: String
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        Text(text)
            .font(fonts.small)
            .foregroundStyle(Theme.Color.statusError.color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

extension SettingsPage {
    /// The icon of an automation in its panel, the page's own.
    @MainActor static var automationIcon: SettingsIcon {
        SettingsIcon(data: SettingsPage.automations.icon)
    }
}
