import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// The properties of a selected line, as `FlowsPage.paneRows(of:)` lists them for its kind, each
/// with its muted line under the control.
struct FlowLineProperties: View {
    var model: SettingsModel
    var ui: FlowsPageUI
    var flow: Flow
    var line: FlowLine
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        VStack(alignment: .leading, spacing: FlowsSettingsMetrics.propRowGap) {
            ForEach(FlowsPage.paneRows(of: line), id: \.self) { row in
                FlowPropertyRow(
                    label: label(row),
                    caption: FlowsPage.caption(for: row, of: line, in: flow, dialect: model.app.flows.dialect),
                    // The set row's only caption says its set is off.
                    captionColor: row == .set ? Theme.Color.statusWaiting : Theme.Color.textMuted
                ) {
                    control(row)
                }
            }
        }
        .padding(FlowsSettingsMetrics.propsInsets)
    }

    private func change(_ edit: @escaping (inout FlowLine) -> Void) {
        ui.actions.change(line.id, in: flow.slug, edit)
    }

    private static let labels: [FlowPaneRow: String] = [
        .kind: "Kind", .when: "When", .fitsWhen: "Fits when", .loadsWhen: "Loads when", .runs: "Runs",
        .does: "Does", .role: "Role", .callItFor: "Call it for", .model: "Model", .access: "Access",
        .event: "Event", .matcher: "Matcher", .set: "Set",
    ]

    private func label(_ row: FlowPaneRow) -> String {
        Self.labels[row] ?? ""
    }

    // MARK: - Controls

    @ViewBuilder private func control(_ row: FlowPaneRow) -> some View {
        switch row {
        case .kind: kindRow
        case .when: whenRow
        case .fitsWhen: fitsWhenRow
        case .loadsWhen: loadsWhenRow
        case .runs: runsRow
        case .does: doesRow
        case .set: setRow
        case .role, .callItFor, .model, .access, .event, .matcher: kindControl(row)
        }
    }

    /// The controls only a role, a finish check handing work to a role, or a hook has.
    @ViewBuilder private func kindControl(_ row: FlowPaneRow) -> some View {
        switch row {
        case .role: roleRow
        case .callItFor: callItForRow
        case .model: modelRow
        case .access: accessRow
        case .event: eventRow
        case .matcher: matcherRow
        default: EmptyView()
        }
    }

    private var kindRow: some View {
        HStack(spacing: FlowsSettingsMetrics.controlGap) {
            Text(FlowsPage.kindLabel(of: line))
                .font(fonts.field)
                .foregroundStyle(Theme.Color.textBody.color)
                .fixedSize()
            Text(FlowsPage.path(of: line, in: flow))
                .font(fonts.monoSmall)
                .foregroundStyle(Theme.Color.textMuted.color)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private func words(_ text: String) -> some View {
        Text(text).font(fonts.field).foregroundStyle(Theme.Color.textBody.color).lineLimit(1)
    }

    @ViewBuilder private var whenRow: some View {
        switch line.kind {
        case .rule, .ruleWhenFits:
            let isFits = if case .ruleWhenFits = line.kind { true } else { false }
            select(
                "when",
                options: [
                    SettingsOption(
                        id: "always",
                        label: "Always",
                        detail: "the agent has it from the start of every session"
                    ),
                    SettingsOption(
                        id: "fits",
                        label: "When it fits",
                        detail: "the agent reads it when the task fits what you write"
                    ),
                ],
                selected: isFits ? "fits" : "always",
                width: FlowsSettingsMetrics.whenWidth,
                listWidth: FlowsSettingsMetrics.choiceListWidth
            ) { id in
                change { line in
                    switch (id, line.kind) {
                    case ("fits", .rule(let text)): line.kind = .ruleWhenFits(when: "", text: text)
                    case ("always", .ruleWhenFits(_, let text)): line.kind = .rule(text: text)
                    default: break
                    }
                }
            }
        case .toolCheck(let check):
            select(
                "when",
                options: FlowsPage.timingChoices(for: check.action).map {
                    SettingsOption(id: $0.id, label: $0.label, detail: $0.detail)
                },
                selected: check.timing.rawValue,
                width: FlowsSettingsMetrics.timingWidth,
                listWidth: FlowsSettingsMetrics.choiceListWidth
            ) { id in
                change { line in
                    guard case .toolCheck(var edited) = line.kind else { return }
                    edited.timing = FlowToolCheck.Timing(rawValue: id) ?? edited.timing
                    line.kind = .toolCheck(edited)
                }
            }
            SettingsTextField(value: check.tools, placeholder: "empty — every tool", width: nil, mono: true) { text in
                change { line in
                    guard case .toolCheck(var edited) = line.kind else { return }
                    edited.tools = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    line.kind = .toolCheck(edited)
                }
            }
            .frame(minWidth: FlowsSettingsMetrics.toolsMinWidth)
            .accessibilityLabel("Tools")
        case .finishCheck(let check):
            select(
                "when",
                options: [
                    SettingsOption(
                        id: FlowFinishCheck.Condition.filesChanged.rawValue,
                        label: "When files changed",
                        detail: "only a reply that changed files"
                    ),
                    SettingsOption(
                        id: FlowFinishCheck.Condition.always.rawValue,
                        label: "Every reply",
                        detail: "each time the agent wants to stop"
                    ),
                ],
                selected: check.condition.rawValue,
                width: FlowsSettingsMetrics.selectWidth,
                listWidth: FlowsSettingsMetrics.choiceListWidth
            ) { id in
                change { line in
                    guard case .finishCheck(var edited) = line.kind else { return }
                    edited.condition = FlowFinishCheck.Condition(rawValue: id) ?? edited.condition
                    line.kind = .finishCheck(edited)
                }
            }
        case .roleDone(let done):
            select(
                "when",
                options: roles.map {
                    SettingsOption(id: $0.id, label: "When \(FlowsPage.roleTitle($0.id, in: flow)) finishes")
                },
                selected: done.role,
                width: FlowsSettingsMetrics.selectWidth
            ) { id in
                change { line in
                    guard case .roleDone(var edited) = line.kind else { return }
                    edited.role = id
                    line.kind = .roleDone(edited)
                }
            }
        default:
            words(FlowsPage.when(of: line, in: flow, dialect: model.app.flows.dialect))
        }
    }

    @ViewBuilder private var fitsWhenRow: some View {
        if case .ruleWhenFits(let when, _) = line.kind {
            let placeholder = "When the agent should read it, such as “tasks that touch the database”"
            FlowTextBox(value: when, placeholder: placeholder) { text in
                change { line in
                    guard case .ruleWhenFits(_, let body) = line.kind else { return }
                    line.kind = .ruleWhenFits(when: Self.oneLine(text), text: body)
                }
            }
            .accessibilityLabel("Fits when")
        }
    }

    @ViewBuilder private var loadsWhenRow: some View {
        if case .skill(let skill) = line.kind {
            FlowTextBox(value: skill.when, placeholder: "When the agent should load the skill") { text in
                change { line in
                    guard case .skill(var edited) = line.kind else { return }
                    edited.when = Self.oneLine(text)
                    line.kind = .skill(edited)
                }
            }
            .accessibilityLabel("Loads when")
        }
    }

    /// A single-line field's value: no line breaks, no blanks around it.
    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    /// The choice, the time limit and Block once on one line; the limit and Block once under the choice when they do not
    /// fit.
    private var runsRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: FlowsSettingsMetrics.controlGap) {
                runsChoice
                timeLimit
                blockOnce
            }
            VStack(alignment: .leading, spacing: FlowsSettingsMetrics.propRowGap) {
                runsChoice
                HStack(spacing: FlowsSettingsMetrics.controlGap) {
                    timeLimit
                    blockOnce
                }
            }
        }
    }

    /// `Block once`, a group of its own after the time limit, while the check runs a command that can stop the agent.
    @ViewBuilder private var blockOnce: some View {
        if let blocking = line.commandBlocking {
            let isOn = blocking == .once
            let toggle = { change { $0.setBlocking(isOn ? .always : .once) } }
            HStack(spacing: DesignTokens.Space.s8) {
                FlowCheckbox(check: isOn ? .on : .off, toggle: toggle)
                    .accessibilityLabel("Block once")
                Text("Block once")
                    .font(fonts.field)
                    .foregroundStyle(Theme.Color.textBody.color)
                    .fixedSize()
                    .contentShape(Rectangle())
                    .onTapGesture(perform: toggle)
                    .accessibilityHidden(true)
            }
            .padding(.leading, DesignTokens.Space.s8)
            .help("Stops the agent once; the same objections again let it through")
        }
    }

    @ViewBuilder private var runsChoice: some View {
        if case .toolCheck(let check) = line.kind {
            let isCommand = if case .command = check.action { true } else { false }
            SettingsSegmented(
                options: [
                    SettingsSegment(id: "command", label: "Command"),
                    SettingsSegment(id: "reminder", label: "Reminder"),
                ],
                selected: isCommand ? "command" : "reminder",
                compact: true
            ) { id in
                change { line in
                    guard case .toolCheck(var edited) = line.kind else { return }
                    let text = FlowsPage.editorText(of: line)
                    edited.action = id == "command" ? .command(text) : .reminder(text)
                    line.kind = .toolCheck(edited)
                }
            }
            .padding(.trailing, DesignTokens.Space.s8)
        }
    }

    /// `Time limit [600] s`: seconds, from 1 to the longest a line may set.
    @ViewBuilder private var timeLimit: some View {
        if let limit = line.timeLimit {
            Text("Time limit").font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
            SettingsTextField(
                value: "\(limit.components.seconds)",
                placeholder: "",
                width: FlowsSettingsMetrics.limitWidth,
                mono: true
            ) { text in
                guard let seconds = Int64(text.trimmingCharacters(in: .whitespaces)) else { return }
                let clamped = Duration.seconds(min(max(seconds, 1), FlowLine.maxTimeLimit.components.seconds))
                change { $0 = Self.withTimeLimit($0, clamped) }
            }
            .multilineTextAlignment(.trailing)
            .accessibilityLabel("Time limit")
            Text("s").font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
        }
    }

    private static func withTimeLimit(_ line: FlowLine, _ limit: Duration) -> FlowLine {
        var line = line
        switch line.kind {
        case .roleDone(var done):
            done.timeLimit = limit
            line.kind = .roleDone(done)
        case .messageCommand(var command):
            command.timeLimit = limit
            line.kind = .messageCommand(command)
        case .toolCheck(var check):
            check.timeLimit = limit
            line.kind = .toolCheck(check)
        case .finishCheck(var check):
            check.timeLimit = limit
            line.kind = .finishCheck(check)
        case .rule, .ruleWhenFits, .skill, .role, .rawHook, .plugin:
            break
        }
        return line
    }

    private var roles: [FlowLine] {
        flow.lines.filter { line in
            if case .role = line.kind { return true }
            return false
        }
    }

    @ViewBuilder private var doesRow: some View {
        if case .finishCheck(let check) = line.kind {
            let selected =
                switch check.action {
                case .command: "command"
                case .handTo: "handTo"
                case .reminder: "reminder"
                }
            SettingsSegmented(
                options: [
                    SettingsSegment(id: "command", label: "Command"),
                    SettingsSegment(
                        id: "handTo",
                        label: "Hand to a role",
                        isEnabled: !roles.isEmpty,
                        hint: roles.isEmpty ? "Add a role first" : nil
                    ),
                    SettingsSegment(id: "reminder", label: "Reminder"),
                ],
                selected: selected,
                compact: true
            ) { [roles] id in
                change { line in
                    guard case .finishCheck(var edited) = line.kind else { return }
                    let text = FlowsPage.editorText(of: line)
                    switch id {
                    case "command": edited.action = .command(text)
                    case "reminder": edited.action = .reminder(text)
                    default:
                        guard let role = roles.first?.id else { return }
                        if case .handTo = edited.action { return }
                        edited.action = .handTo(role: role, message: text)
                    }
                    line.kind = .finishCheck(edited)
                }
            }
        }
    }

    @ViewBuilder private var roleRow: some View {
        if case .finishCheck(let check) = line.kind, case .handTo(let role, _) = check.action {
            select(
                "role",
                options: roles.map {
                    guard case .role(let role) = $0.kind else { return SettingsOption(id: $0.id, label: $0.id) }
                    return SettingsOption(
                        id: $0.id,
                        label: $0.title.isEmpty ? $0.id : $0.title,
                        note: FlowsPage.modelName(role.model)
                    )
                },
                selected: role,
                width: FlowsSettingsMetrics.selectWidth
            ) { id in
                change { line in
                    guard case .finishCheck(var edited) = line.kind, case .handTo(_, let message) = edited.action else {
                        return
                    }
                    edited.action = .handTo(role: id, message: message)
                    line.kind = .finishCheck(edited)
                }
            }
        }
    }

    @ViewBuilder private var callItForRow: some View {
        if case .role(let role) = line.kind {
            // Two lines, as Loads when: what a role is called for is often a sentence.
            FlowTextBox(value: role.callItFor, placeholder: "When the agent should hand work to it") { text in
                change { line in
                    guard case .role(var edited) = line.kind else { return }
                    edited.callItFor = Self.oneLine(text)
                    line.kind = .role(edited)
                }
            }
            .accessibilityLabel("Call it for")
        }
    }

    @ViewBuilder private var modelRow: some View {
        if case .role(let role) = line.kind {
            select(
                "model",
                options: FlowRole.Model.allCases.map {
                    SettingsOption(
                        id: $0.rawValue,
                        label: FlowsPage.modelName($0),
                        note: $0 == .sameAsMain ? "default" : nil
                    )
                },
                selected: role.model.rawValue,
                width: FlowsSettingsMetrics.selectWidth
            ) { id in
                change { line in
                    guard case .role(var edited) = line.kind else { return }
                    edited.model = FlowRole.Model(rawValue: id) ?? edited.model
                    line.kind = .role(edited)
                }
            }
        }
    }

    @ViewBuilder private var accessRow: some View {
        if case .role(let role) = line.kind {
            SettingsSegmented(
                options: [
                    SettingsSegment(id: FlowRole.Access.readOnly.rawValue, label: "Read only"),
                    SettingsSegment(id: FlowRole.Access.canEdit.rawValue, label: "Can edit"),
                ],
                selected: role.access.rawValue,
                compact: true
            ) { id in
                change { line in
                    guard case .role(var edited) = line.kind else { return }
                    edited.access = FlowRole.Access(rawValue: id) ?? edited.access
                    line.kind = .role(edited)
                }
            }
        }
    }

    private var dialect: any FlowDialect { model.app.flows.dialect }

    @ViewBuilder private var eventRow: some View {
        if case .rawHook(let hook) = line.kind {
            select(
                "event",
                options: FlowsPage.hookEvents(with: hook.event, dialect: dialect).map {
                    SettingsOption(
                        id: $0,
                        label: $0,
                        note: dialect.ownEvents.contains($0) ? "Drakkar’s" : dialect.eventPhrase($0)
                    )
                },
                selected: hook.event,
                width: FlowsSettingsMetrics.selectWidth,
                listWidth: FlowsSettingsMetrics.choiceListWidth,
                monoLabels: true
            ) { id in
                change { line in
                    guard case .rawHook(var edited) = line.kind else { return }
                    edited.event = id
                    line.kind = .rawHook(edited)
                }
            }
        }
    }

    @ViewBuilder private var matcherRow: some View {
        if case .rawHook(let hook) = line.kind {
            SettingsTextField(
                value: hook.matcher,
                placeholder: "empty — always",
                width: FlowsSettingsMetrics.selectWidth,
                mono: true
            ) { text in
                change { line in
                    guard case .rawHook(var edited) = line.kind else { return }
                    edited.matcher = Self.oneLine(text)
                    line.kind = .rawHook(edited)
                }
            }
            .accessibilityLabel("Matcher")
        }
    }

    private static let noSet = "+none"

    @ViewBuilder private var setRow: some View {
        select(
            "set",
            options: [SettingsOption(id: Self.noSet, label: "None", note: "top of the flow")]
                + flow.sets.map { SettingsOption(id: $0.id, label: $0.name.isEmpty ? $0.id : $0.name) },
            selected: line.set.flatMap { flow.set($0)?.id } ?? Self.noSet,
            width: FlowsSettingsMetrics.setWidth
        ) { id in
            model.flowsPage.keepSelectionInSight(in: flow.slug)
            change { $0.set = id == Self.noSet ? nil : id }
        }
    }

    // MARK: - Select

    private func select(
        _ name: String,
        options: [SettingsOption],
        selected: String,
        width: CGFloat,
        listWidth: CGFloat? = nil,
        monoLabels: Bool = false,
        pick: @escaping (String) -> Void
    ) -> some View {
        let menu = FlowMenu.select(name)
        return SettingsSelect(
            options: options,
            selected: selected,
            width: width,
            listWidth: listWidth,
            compact: true,
            ticksCurrent: true,
            boldsCurrent: true,
            monoLabels: monoLabels,
            isOpen: Binding(
                get: { model.openMenu == menu },
                set: { isOpen in
                    if isOpen { ui.endEditing() }
                    model.openMenu = isOpen ? menu : nil
                }
            ),
            pick: pick
        )
        .accessibilityLabel(name.capitalized)
        .accessibilityValue(options.first { $0.id == selected }?.label ?? "")
    }
}
