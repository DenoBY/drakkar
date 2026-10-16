import AppKit
import DrakkarCore
import DrakkarState
import SwiftUI

/// What a line's row and editor do through the page.
struct FlowLineActions {
    var save: (FlowLine) -> Void
    var allow: (FlowLine) -> Void
    var remove: (FlowLine) -> Void
    /// Saves the line as it was when opened; the flag says whether it was waiting for Allow then.
    var revert: (FlowLine, Bool) -> Void
}

/// A line of a flow: its switch, its words and a note; a click opens it in place.
struct FlowLineRow: View {
    var model: SettingsModel
    var flow: Flow
    var row: FlowRow
    var actions: FlowLineActions
    @Environment(\.settingsFonts) private var fonts

    private var line: FlowLine { row.line }
    private var state: FlowsPageState { model.flowsPage }
    private var isOpen: Bool { state.openLine == line.id }
    /// Whether an imported plugin of the line loads, `nil` for a line of another kind.
    private var pluginStatus: FlowPluginStatus? {
        guard case .plugin = line.kind else { return nil }
        return model.app.flows.pluginStatuses(of: flow)[line.id]
    }
    private var isWaiting: Bool {
        guard let pluginStatus else { return model.app.flows.isAwaitingApproval(line.id, in: flow.slug) }
        if case .waitingForAllow = pluginStatus { return true }
        return false
    }
    private var isLit: Bool { line.enabled && !isWaiting }
    /// Why the line waits for Allow, for its detail and its switch.
    private var waitReason: FlowWaitReason { model.app.flows.waitReason(of: line.id, in: flow.slug) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DesignTokens.Space.s12) {
                Button {
                    var toggled = line
                    toggled.enabled.toggle()
                    actions.save(toggled)
                } label: {
                    SettingsSwitchTrack(isOn: isLit).contentShape(Rectangle())
                }
                .settingsButtonStyle(enabled: !isWaiting)
                .disabled(isWaiting)
                .frame(width: FlowsSettingsMetrics.switchColumn)
                .help(
                    isWaiting
                        ? FlowsPage.waitingSwitchHelp(waitReason)
                        : isLit ? "Turn off; it stays in the flow" : "Turn on"
                )
                .accessibilityLabel(title.isEmpty ? "New line" : title)
                .accessibilityAddTraits(.isToggle)
                .accessibilityValue(isLit ? "on" : "off")
                Button {
                    model.openMenu = nil
                    state.open(isOpen ? nil : line.id)
                } label: {
                    Text(title.isEmpty ? "New — give it a name" : title)
                        .font(fonts.body)
                        .foregroundStyle(titleColor.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, minHeight: FlowsSettingsMetrics.rowMinHeight, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .settingsButtonStyle()
                .accessibilityAddTraits(isOpen ? .isSelected : [])
                HStack(spacing: DesignTokens.Space.s10) {
                    // Not fixed-size: a long `when` or command would widen the page past the window.
                    // An HStack gives a short note its whole width and a long one at most half the row.
                    Text(detail)
                        .foregroundStyle(detailColor.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(detail)
                    if isWaiting {
                        SettingsLink(title: "Allow") { actions.allow(line) }
                            .help(
                                pluginStatus == nil
                                    ? "Turns it on: Drakkar will run this command in every project with this flow"
                                    : "Shows what it runs first; then claude loads it in every project with this flow"
                            )
                            .fixedSize()
                    }
                }
                .font(fonts.small)
            }
            .padding(.leading, row.isNested ? FlowsSettingsMetrics.nestedRowLeading : FlowsSettingsMetrics.rowLeading)
            .padding(.trailing, FlowsSettingsMetrics.rowLeading)
            .padding(.vertical, DesignTokens.Space.s2)
            if isOpen {
                FlowLineEditor(
                    model: model,
                    flow: flow,
                    line: line,
                    isNested: row.isNested,
                    wasWaiting: isWaiting,
                    save: actions.save,
                    revert: actions.revert,
                    remove: { actions.remove(line) }
                )
            }
        }
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                .fill(isOpen ? Theme.Color.surfaceChrome.color : Color.clear)
        )
    }

    private var title: String { FlowsPage.title(of: row) }

    private var detail: String {
        if let pluginStatus { return FlowsPage.pluginDetail(pluginStatus) }
        return isWaiting ? FlowsPage.waitingText(waitReason) : FlowsPage.detail(of: line, in: flow)
    }

    private var detailColor: RGBA {
        if case .clash = pluginStatus { return Theme.Color.statusError }
        return isWaiting ? Theme.Color.statusWaiting : Theme.Color.textMuted
    }

    private var titleColor: RGBA {
        if title.isEmpty { return Theme.Color.textFaint }
        return isLit ? Theme.Color.textPrimary : Theme.Color.textMuted
    }
}

/// An open line: its name and the fields of its kind, then History, Revert, Delete and Done.
///
/// Every field saves on its own; Revert brings back the line as opened; Done only closes.
private struct FlowLineEditor: View {
    var model: SettingsModel
    var flow: Flow
    var line: FlowLine
    var isNested: Bool
    var save: (FlowLine) -> Void
    var revert: (FlowLine, Bool) -> Void
    var remove: () -> Void
    /// The line as last saved from here: a second change made before the flow reloads builds on it.
    @State private var current: FlowLine
    /// The line when it was opened, and whether it waited for Allow then: what Revert brings back.
    @State private var opened: FlowLine
    @State private var openedWaiting: Bool
    @State private var openedSaved: Bool
    /// Bumped when Revert or History replaces the line: the fields are made anew, and a commit from
    /// an old field (its text losing focus or going away) is dropped instead of undoing the change.
    @State private var revision = 0
    @Environment(\.settingsFonts) private var fonts

    init(
        model: SettingsModel,
        flow: Flow,
        line: FlowLine,
        isNested: Bool,
        wasWaiting: Bool,
        save: @escaping (FlowLine) -> Void,
        revert: @escaping (FlowLine, Bool) -> Void,
        remove: @escaping () -> Void
    ) {
        self.model = model
        self.flow = flow
        self.line = line
        self.isNested = isNested
        self.save = save
        self.revert = revert
        self.remove = remove
        _current = State(initialValue: line)
        _opened = State(initialValue: line)
        _openedWaiting = State(initialValue: wasWaiting)
        _openedSaved = State(initialValue: flow.line(line.id) != nil)
    }

    private var state: FlowsPageState { model.flowsPage }
    private var isSaved: Bool { flow.line(line.id) != nil }
    private var isPlugin: Bool {
        if case .plugin = current.kind { return true }
        return false
    }

    private enum Menu {
        static let select = "flows.select"
        static let history = "flows.history"
    }

    var body: some View {
        let rev = revision
        VStack(alignment: .leading, spacing: DesignTokens.Space.s10) {
            Group {
                if case .plugin = current.kind {
                    EmptyView()
                } else {
                    field("Name", hint: current.title.isEmpty ? "Shown in the list; claude sees it too." : nil) {
                        SettingsTextField(value: current.title, placeholder: "", width: nil, mono: false) { text in
                            change(rev) { $0.title = text.trimmingCharacters(in: .whitespacesAndNewlines) }
                        }
                    }
                }
                kindFields
            }
            .id(rev)
            // What Allow would let run: never hidden behind the Files field's "+N more".
            if model.app.flows.isAwaitingApproval(line.id, in: flow.slug), let runs = FlowsPage.runsText(of: line) {
                Text(runs)
                    .font(fonts.small)
                    .foregroundStyle(Theme.Color.statusWaiting.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if let problem = state.problem, problem.line == line.id {
                HStack(spacing: DesignTokens.Space.s10) {
                    Text(problem.text)
                        .foregroundStyle(Theme.Color.statusError.color)
                        .fixedSize(horizontal: false, vertical: true)
                    if let file = problem.file {
                        SettingsLink(title: "Reveal in Finder") { model.reveal(file) }
                    }
                }
                .font(fonts.small)
            }
            actions.zIndex(model.openMenu == Menu.history ? 1 : 0)
        }
        .padding(
            EdgeInsets(
                top: DesignTokens.Space.s4,
                leading: isNested ? FlowsSettingsMetrics.nestedFieldsLeading : FlowsSettingsMetrics.fieldsLeading,
                bottom: DesignTokens.Space.s12,
                trailing: DesignTokens.Space.s10
            )
        )
        .onChange(of: line) { _, new in current = new }
    }

    private func change(_ rev: Int, _ edit: (inout FlowLine) -> Void) {
        guard rev == revision else { return }
        var next = current
        edit(&next)
        guard next != current else { return }
        current = next
        save(next)
    }

    // MARK: - Fields by kind

    @ViewBuilder private var kindFields: some View {
        switch current.kind {
        case .rule(let text):
            area("Text", text, hint: "Claude has this from the start of every session with this flow.") {
                $0.kind = .rule(text: $1)
            }
        case .ruleWhenFits(let when, let text):
            input("When", when) { line, value in line.kind = .ruleWhenFits(when: value, text: text) }
            area(
                "Text",
                text,
                hint: "Only the “When” line sits in claude’s context; it reads the text when the task fits."
            ) { line, value in line.kind = .ruleWhenFits(when: when, text: value) }
        case .skill(let skill):
            input("When", skill.when) { line, value in
                var edited = skill
                edited.when = value
                line.kind = .skill(edited)
            }
            let hint = "SKILL.md below its header: claude reads it when the task fits."
            area("Text", skill.body, hint: hint) { line, value in
                var edited = skill
                edited.body = value
                line.kind = .skill(edited)
            }
            skillFiles(skill)
        case .role(let role):
            roleFields(role)
        case .roleDone(let done):
            let role = FlowsPage.roleTitle(done.role, in: flow)
            command(
                done.command,
                limit: done.timeLimit,
                hint: "Runs in the tab’s folder when the \(role) reports back. If it fails, the \(role) gets the "
                    + "output and keeps working, so claude only sees a report that builds."
            ) { line, command, limit in
                line.kind = .roleDone(FlowRoleDone(role: done.role, command: command, timeLimit: limit))
            }
        case .messageCommand(let command):
            self.command(
                command.command,
                limit: command.timeLimit,
                hint: "Runs when you send a message; what it prints is added to the message for claude. "
                    + "You never see it in the prompt."
            ) { line, text, limit in line.kind = .messageCommand(FlowCommand(command: text, timeLimit: limit)) }
        case .toolCheck(let check):
            toolCheckFields(check)
        case .finishCheck(let check):
            finishCheckFields(check)
        case .rawHook(let hook):
            hookFields(hook)
        case .plugin(let name):
            pluginFields(name)
        }
    }

    /// Where an imported plugin came from, with Update for a repository, and what it holds.
    @ViewBuilder private func pluginFields(_ name: String) -> some View {
        let status = model.app.flows.pluginStatuses(of: flow)[current.id]
        let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        field("Source", hint: nil) {
            HStack(spacing: DesignTokens.Space.s12) {
                Text(status?.plugin?.source.text(home: String(home.dropLast(home.hasSuffix("/") ? 1 : 0))) ?? name)
                    .font(fonts.mono)
                    .foregroundStyle(Theme.Color.textBody.color)
                if case .git = status?.plugin?.source {
                    SettingsLink(title: "Update") { update(name) }
                        .help("Pulls the plugin again from its source")
                }
            }
            .padding(.top, SettingsMetrics.labelTop)
        }
        field("Contains", hint: "Loaded as it is; ask claude or edit its own files to change it.") {
            Text(status.map(FlowsPage.pluginDetail) ?? "")
                .font(fonts.small)
                .foregroundStyle(Theme.Color.textBody.color)
                .padding(.top, SettingsMetrics.labelTop)
        }
    }

    private func update(_ slug: String) {
        let id = current.id
        Task { [state, flows = model.app.flows] in
            do {
                try await flows.updatePlugin(slug)
                if state.problem?.line == id { state.problem = nil }
            } catch {
                state.problem = FlowProblem(
                    line: id,
                    text: "Couldn’t update: " + FlowsPage.importProblem(error, action: "update")
                )
            }
        }
    }

    @ViewBuilder private func skillFiles(_ skill: FlowSkill) -> some View {
        if skill.isFolder {
            skillFolder(skill)
        } else {
            skillFile
        }
    }

    /// The files of a skill folder, with Reveal in Finder on the folder.
    private func skillFolder(_ skill: FlowSkill) -> some View {
        field(
            "Files",
            hint: "A skill folder: claude reads SKILL.md when the task fits and may use the files next to it."
        ) {
            VStack(alignment: .leading, spacing: DesignTokens.Space.s4) {
                HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Space.s12) {
                    Text(FlowsPage.skillFilesText(skill))
                        .font(fonts.mono)
                        .foregroundStyle(Theme.Color.textBody.color)
                        .fixedSize(horizontal: false, vertical: true)
                    if isSaved, let folder = model.flowsFolder {
                        SettingsLink(title: "Reveal in Finder") {
                            model.reveal(folder.appending(path: flow.slug).appending(path: current.id))
                        }
                        .help("The skill’s folder: SKILL.md and the files next to it")
                    }
                }
                // Symlinks are not part of the skill: say which were left out.
                ForEach(FlowsPage.skipped(current.id, in: flow.slug, issues: model.app.flows.issues), id: \.self) {
                    Text($0)
                        .font(fonts.small)
                        .foregroundStyle(Theme.Color.statusWaiting.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.top, SettingsMetrics.labelTop)
        }
    }

    /// A skill kept as one file, as written before skills were folders.
    private var skillFile: some View {
        field("File", hint: "The skill’s text is in this file; claude reads it when the task fits.") {
            HStack(spacing: DesignTokens.Space.s12) {
                Text("\(flow.slug)/\(FlowFile.fileName(of: current.id))")
                    .font(fonts.mono)
                    .foregroundStyle(Theme.Color.textBody.color)
                if isSaved, let folder = model.flowsFolder {
                    SettingsLink(title: "Reveal in Finder") {
                        model.reveal(
                            folder.appending(path: flow.slug).appending(path: FlowFile.fileName(of: current.id))
                        )
                    }
                    .help("The skill’s file: its header and its SKILL.md text")
                }
            }
            .padding(.top, SettingsMetrics.labelTop)
        }
    }

    @ViewBuilder private func roleFields(_ role: FlowRole) -> some View {
        let rev = revision
        input("Call it for", role.callItFor) { line, value in
            var edited = role
            edited.callItFor = value
            line.kind = .role(edited)
        }
        area("Instructions", role.instructions, hint: nil) { line, value in
            var edited = role
            edited.instructions = value
            line.kind = .role(edited)
        }
        select(
            "Model",
            options: FlowRole.Model.allCases.map {
                SettingsOption(
                    id: $0.rawValue,
                    label: FlowsPage.modelName($0),
                    note: $0 == .sameAsMain ? "default" : nil
                )
            },
            selected: role.model.rawValue,
            hint: nil
        ) { line, id in
            var edited = role
            edited.model = FlowRole.Model(rawValue: id) ?? .sameAsMain
            line.kind = .role(edited)
        }
        field("Access", hint: nil) {
            SettingsSegmented(
                options: [
                    SettingsSegment(id: FlowRole.Access.readOnly.rawValue, label: "Read only"),
                    SettingsSegment(id: FlowRole.Access.canEdit.rawValue, label: "Can edit"),
                ],
                selected: role.access.rawValue,
                compact: true
            ) { id in
                change(rev) { line in
                    var edited = role
                    edited.access = FlowRole.Access(rawValue: id) ?? .readOnly
                    line.kind = .role(edited)
                }
            }
        }
    }

    @ViewBuilder private func toolCheckFields(_ check: FlowToolCheck) -> some View {
        switch check.action {
        case .command(let text):
            command(
                text,
                limit: check.timeLimit,
                hint: "Runs after each edit; $FILE is the edited file. If it fails, claude sees the output."
            ) { line, text, limit in
                var edited = check
                edited.action = .command(text)
                edited.timeLimit = limit
                line.kind = .toolCheck(edited)
            }
        case .reminder(let text):
            let hint = "Claude gets this just before the command runs; nothing is blocked."
            area("Text", text, hint: hint) { line, value in
                var edited = check
                edited.action = .reminder(value)
                line.kind = .toolCheck(edited)
            }
        }
    }

    @ViewBuilder private func finishCheckFields(_ check: FlowFinishCheck) -> some View {
        switch check.action {
        case .command(let text):
            command(
                text,
                limit: check.timeLimit,
                hint: "Runs in the tab’s folder when claude wants to stop. If it fails, claude gets the output "
                    + "and keeps working."
            ) { line, text, limit in
                var edited = check
                edited.action = .command(text)
                edited.timeLimit = limit
                line.kind = .finishCheck(edited)
            }
        case .handTo(let role, let message):
            select(
                "Role",
                options: flow.lines.compactMap { line -> SettingsOption? in
                    guard case .role = line.kind else { return nil }
                    return SettingsOption(id: line.id, label: line.title.isEmpty ? line.id : line.title)
                },
                selected: role,
                hint: "When claude wants to stop and files changed, it runs this role on them and fixes what it "
                    + "finds. Once per reply."
            ) { line, id in
                var edited = check
                edited.action = .handTo(role: id, message: message)
                line.kind = .finishCheck(edited)
            }
        case .reminder(let text):
            area("Text", text, hint: "Claude gets this when it wants to stop, once per reply.") { line, value in
                var edited = check
                edited.action = .reminder(value)
                line.kind = .finishCheck(edited)
            }
        }
    }

    @ViewBuilder private func hookFields(_ hook: FlowRawHook) -> some View {
        select(
            "Event",
            options: FlowsPage.hookEvents(with: hook.event).map {
                SettingsOption(id: $0, label: $0, note: FlowsPage.drakkarEvents.contains($0) ? "Drakkar’s" : nil)
            },
            selected: hook.event,
            hint: "Any Claude Code hook event. Drakkar’s own events are marked: a hook there would fight Drakkar."
        ) { line, id in line.kind = .rawHook(FlowRawHook(event: id, matcher: hook.matcher, handler: hook.handler)) }
        input(
            "Matcher",
            hook.matcher,
            mono: true,
            hint: "What the event is filtered on: a tool name, auto or manual for compaction… Empty: always."
        ) { line, value in line.kind = .rawHook(FlowRawHook(event: hook.event, matcher: value, handler: hook.handler)) }
        area(
            "Hook",
            hook.handler,
            mono: true,
            hint: "As in Claude Code settings: command, http, mcp_tool, prompt or agent. Drakkar passes it as it is."
        ) { line, value in line.kind = .rawHook(FlowRawHook(event: hook.event, matcher: hook.matcher, handler: value)) }
    }

    // MARK: - Field kinds

    private func field(_ label: String, hint: String?, @ViewBuilder control: () -> some View) -> some View {
        HStack(alignment: .top, spacing: DesignTokens.Space.s12) {
            Text(label)
                .font(fonts.small)
                .foregroundStyle(Theme.Color.textMuted.color)
                .padding(.top, SettingsMetrics.labelTop)
                .frame(width: FlowsSettingsMetrics.fieldLabelWidth, alignment: .leading)
            VStack(alignment: .leading, spacing: SettingsMetrics.labelTop) {
                control().zIndex(1)
                if let hint {
                    Text(hint)
                        .font(fonts.small)
                        .foregroundStyle(Theme.Color.textMuted.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: FlowsSettingsMetrics.hintWidth, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func input(
        _ label: String,
        _ value: String,
        mono: Bool = false,
        hint: String? = nil,
        apply: @escaping (inout FlowLine, String) -> Void
    ) -> some View {
        let rev = revision
        return field(label, hint: hint) {
            SettingsTextField(value: value, placeholder: "", width: nil, mono: mono) { text in
                change(rev) { apply(&$0, text.trimmingCharacters(in: .whitespacesAndNewlines)) }
            }
        }
    }

    private func area(
        _ label: String,
        _ value: String,
        mono: Bool = false,
        minHeight: CGFloat = SettingsMetrics.editorMinHeight,
        hint: String?,
        apply: @escaping (inout FlowLine, String) -> Void
    ) -> some View {
        let rev = revision
        return field(label, hint: hint) {
            SettingsTextEditor(value: value, mono: mono, minHeight: minHeight) { text in
                // The file keeps no blank lines around the text.
                change(rev) { apply(&$0, text.trimmingCharacters(in: .whitespacesAndNewlines)) }
            }
        }
    }

    private func select(
        _ label: String,
        options: [SettingsOption],
        selected: String,
        hint: String?,
        apply: @escaping (inout FlowLine, String) -> Void
    ) -> some View {
        let menu = Menu.select + "." + label
        let rev = revision
        return field(label, hint: hint) {
            SettingsSelect(
                options: options,
                selected: selected,
                width: FlowsSettingsMetrics.selectWidth,
                compact: true,
                isOpen: Binding(get: { model.openMenu == menu }, set: { model.openMenu = $0 ? menu : nil })
            ) { id in change(rev) { apply(&$0, id) } }
        }
        .zIndex(model.openMenu == menu ? 1 : 0)
    }

    /// A command with its time limit.
    @ViewBuilder private func command(
        _ text: String,
        limit: Duration,
        hint: String,
        apply: @escaping (inout FlowLine, String, Duration) -> Void
    ) -> some View {
        // Several lines: a script must read as one and keep its line breaks.
        area("Command", text, mono: true, minHeight: SettingsMetrics.commandMinHeight, hint: nil) { line, value in
            apply(&line, value, limit)
        }
        select(
            "Time limit",
            options: FlowsPage.timeLimits(for: current, current: limit).map {
                SettingsOption(id: "\($0.components.seconds)", label: FlowsPage.timeLimitText($0))
            },
            selected: "\(limit.components.seconds)",
            hint: hint
        ) { line, id in apply(&line, text, .seconds(Int64(id) ?? limit.components.seconds)) }
    }

    // MARK: - History, Revert, Delete, Done

    private var actions: some View {
        HStack(spacing: DesignTokens.Space.s12) {
            if isSaved {
                Button {
                    toggleHistory()
                } label: {
                    HStack(spacing: DesignTokens.Space.s6) {
                        Text("History").font(fonts.small).foregroundStyle(Theme.Color.textBody.color)
                        SettingsIcon(data: Icon.chevronDown.pathData)
                            .icon(
                                size: FlowsSettingsMetrics.chevron,
                                color: Theme.Color.textMuted.color,
                                lineWidth: Icon.chevronDown.strokeWidth
                            )
                    }
                    .padding(.horizontal, DesignTokens.Space.s8)
                    .frame(height: FlowsSettingsMetrics.actionHeight)
                    .background(
                        RoundedRectangle(cornerRadius: SettingsMetrics.segmentRadius)
                            .fill(model.openMenu == Menu.history ? Theme.Color.surfaceSelected.color : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: SettingsMetrics.segmentRadius)
                            .strokeBorder(Theme.Color.borderControl.color)
                    )
                    .contentShape(Rectangle())
                }
                .settingsButtonStyle()
                .help("Earlier versions of this line; one brings it back")
                .settingsMenu(isOpen: model.openMenu == Menu.history, below: FlowsSettingsMetrics.actionHeight) {
                    SettingsMenu(items: historyItems, width: FlowsSettingsMetrics.historyWidth, pick: restore)
                }
            }
            Spacer(minLength: 0)
            // A new line has nothing to go back to; Delete drops it.
            if openedSaved, current != opened {
                Button {
                    model.openMenu = nil
                    replace(with: opened)
                    revert(opened, openedWaiting)
                } label: {
                    Text("Revert").font(fonts.small).foregroundStyle(Theme.Color.textBody.color)
                }
                .settingsButtonStyle()
                .help("Back to how it was when you opened it")
            }
            Button(action: remove) {
                Text(isPlugin ? "Remove" : "Delete").font(fonts.small).foregroundStyle(Theme.Color.statusError.color)
            }
            .settingsButtonStyle()
            .help(
                isPlugin
                    ? "Gone from this flow; its copy goes too when no flow loads it"
                    : "Gone from this flow; its text stays in History"
            )
            Button {
                model.openMenu = nil
                state.open(nil)
            } label: {
                Text("Done")
                    .font(fonts.small)
                    .foregroundStyle(Theme.Color.textBody.color)
                    .padding(.horizontal, DesignTokens.Space.s10)
                    .frame(height: FlowsSettingsMetrics.actionHeight)
                    .overlay(
                        RoundedRectangle(cornerRadius: SettingsMetrics.segmentRadius)
                            .strokeBorder(Theme.Color.borderControl.color)
                    )
                    .contentShape(Rectangle())
            }
            .settingsButtonStyle()
            .help("Closes it; changes are already saved")
        }
    }

    private func toggleHistory() {
        guard model.openMenu != Menu.history else {
            model.openMenu = nil
            return
        }
        model.openMenu = Menu.history
        let id = line.id
        let slug = flow.slug
        Task { [state, flows = model.app.flows] in
            let entries = await flows.history(of: id, in: slug)
            // Re-check after await: another line may be open by now.
            guard state.openLine == id else { return }
            state.history = entries
        }
    }

    private var historyItems: [SettingsMenuItem] {
        let now = SettingsMenuItem(
            id: "now",
            label: FlowsPage.summary(of: current),
            note: "now",
            monoNote: true,
            help: "Now",
            isTicked: true,
            isSelected: true
        )
        return [now]
            + state.history.enumerated().map { index, entry in
                SettingsMenuItem(
                    id: "\(index)",
                    label: entry.line.map(FlowsPage.summary(of:)) ?? "A version that no longer reads",
                    note: entry.date.map { $0.formatted(.dateTime.month(.abbreviated).day().hour().minute()) },
                    monoNote: true,
                    help: "Brings this back",
                    isTicked: false,
                    isEnabled: entry.line != nil
                )
            }
    }

    private func restore(_ id: String) {
        model.openMenu = nil
        guard let index = Int(id), state.history.indices.contains(index), var old = state.history[index].line else {
            return
        }
        old.id = current.id
        replace(with: old)
        save(old)
    }

    /// Shows `line` in fresh fields, so text still in an old field cannot be saved over it.
    private func replace(with line: FlowLine) {
        current = line
        revision += 1
    }
}
