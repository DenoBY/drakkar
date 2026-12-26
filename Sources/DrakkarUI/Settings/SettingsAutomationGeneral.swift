import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// A row of an automation's fields: the label, then the control and the words under it.
private struct AutomationFieldRow<Content: View>: View {
    var label: String
    @ViewBuilder var content: Content
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        HStack(alignment: .top, spacing: FlowsSettingsMetrics.propColumnGap) {
            Text(label)
                .font(fonts.small)
                .foregroundStyle(Theme.Color.textMuted.color)
                .padding(.top, SettingsMetrics.labelTop)
                .frame(width: FlowsSettingsMetrics.labelWidth, alignment: .leading)
            VStack(alignment: .leading, spacing: DesignTokens.Space.s4) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The muted line under a control.
private struct AutomationHint: View {
    var text: String
    var color = Theme.Color.textMuted
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        Text(text)
            .font(fonts.font(DesignTokens.Text.hint))
            .lineSpacing(AutomationsMetrics.hintLineGap)
            .foregroundStyle(color.color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A short mono field that saves when it loses focus or on Return, if `accepts` takes the text; otherwise it puts
/// back what it had, unless it was told to keep what was typed so that the user can correct it.
private struct AutomationShortField: View {
    var value: String
    var label: String
    var width: CGFloat
    var alignment: TextAlignment = .leading
    var isEnabled = true
    var keepsRefused = false
    var accepts: (String) -> Bool
    @State private var text = ""
    @FocusState private var focused: Bool
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.plain)
            .font(fonts.mono)
            .multilineTextAlignment(alignment)
            .foregroundStyle((isEnabled ? Theme.Color.textPrimary : Theme.Color.textFaint).color)
            .focused($focused)
            .disabled(!isEnabled)
            .padding(.horizontal, DesignTokens.Space.s8)
            .frame(width: width, height: DesignTokens.Size.control)
            .modifier(SettingsFieldBackground(focused: focused))
            .accessibilityLabel(label)
            .onAppear { text = value }
            .onChange(of: value) { _, new in if !focused { text = new } }
            .onChange(of: focused) { _, isFocused in if !isFocused { save() } }
            .onSubmit(save)
            .onExitCommand {
                text = value
                focused = false
            }
            .onDisappear { if text != value { _ = accepts(text) } }
    }

    private func save() {
        guard text != value else { return }
        if !accepts(text), !keepsRefused { text = value }
    }
}

/// An automation's fields, scrolling on their own when they don't fit.
struct AutomationGeneralFields: View {
    var model: SettingsModel
    var ui: AutomationsPageUI
    var entry: AutomationEntry
    var automation: Automation
    @State private var cronProblem: String?
    /// Whether the menu of Project is open, which lights its field.
    @State private var projectMenuOpen = false
    /// The model a change of the agent took away, until the user picks one or leaves the automation.
    @State private var lostModel: LostModel?
    @Environment(\.settingsFonts) private var fonts

    private struct LostModel: Equatable {
        var slug: String
        var label: String
    }

    private var slug: String { entry.slug }
    private var files: [AutomationFileRow] { model.automationsPage.files[slug] ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: FlowsSettingsMetrics.propRowGap) {
            machineStrips
            if let machines = model.automationMachines, machines.showsWhere { whereRow(machines) }
            Group {
                projectRow
                whenRow
                runFirstRow
                runAfterRow
                showRow
                agentRow
                tasksAtOnceRow
            }
            // Its machine does not answer, or it is on its way: nothing is queued.
            .disabled(model.automationMachines?.isReadOnly(slug) == true)
        }
        .padding(
            EdgeInsets(
                top: DesignTokens.Space.s4,
                leading: FlowsSettingsMetrics.propsInsets.leading,
                bottom: DesignTokens.Space.s10,
                trailing: FlowsSettingsMetrics.propsInsets.trailing
            )
        )
    }

    private func select(
        _ label: String,
        options: [SettingsOption],
        selected: String,
        width: CGFloat,
        listWidth: CGFloat? = nil,
        monoLabels: Bool = false,
        opensAbove: Bool = false,
        fieldNote: String? = nil,
        pick: @escaping (String) -> Void
    ) -> some View {
        let id = "automations.select.\(label)"
        return SettingsSelect(
            options: options,
            selected: selected,
            fieldNote: fieldNote,
            width: width,
            listWidth: listWidth,
            compact: true,
            ticksCurrent: true,
            monoLabels: monoLabels,
            opensAbove: opensAbove,
            isOpen: Binding(
                get: { model.openMenu == id },
                set: { model.openMenu = $0 ? id : nil }
            ),
            pick: pick
        )
        .accessibilityLabel(label)
        .accessibilityValue(options.first { $0.id == selected }?.label ?? "")
    }

    // MARK: - Where to run

    private static let connectServer = "\u{0}connect"

    /// This Mac, then the servers with what is wrong there, then Connect a server….
    private func whereRow(_ machines: AutomationMachines) -> some View {
        var options =
            machines.machines.all.map { machine in
                let isAble = machine.kind == .thisMac || agents(onServer: machine).contains(automation.agent)
                return SettingsOption(
                    id: machine.name,
                    label: machine.name,
                    note: isAble ? machines.note(of: machine) : "no \(automation.agent.displayName) there",
                    noteColor: {
                        if isAble, case .failed = machine.health { return Theme.Color.statusError }
                        return nil
                    }(),
                    isEnabled: isAble
                )
            }
        options[options.count - 1].isSeparated = true
        options.append(SettingsOption(id: Self.connectServer, label: "Connect a server…"))
        return AutomationFieldRow(label: "Where to run") {
            select(
                "Where to run",
                options: options,
                selected: machines.machine(of: slug).name,
                width: AutomationsMetrics.projectWidth,
                listWidth: FlowsSettingsMetrics.choiceListWidth
            ) { id in
                if id == Self.connectServer {
                    machines.machines.perform(.connectServer)
                } else {
                    machines.pick(id, for: slug, named: entry.displayName)
                }
            }
            .disabled(machines.isReadOnly(slug))
            if let problem = machines.problem(of: slug) { ProblemBox(reason: problem.reason, detail: problem.whatToDo) }
            AutomationHint(text: machines.runsNote(of: slug, mode: model.app.automations.mode))
        }
        .onDisappear { machines.leave(slug) }
    }

    /// Over the fields: the machine that does not answer, or cannot run commands without a sandbox.
    @ViewBuilder private var machineStrips: some View {
        if let machines = model.automationMachines {
            let machine = machines.machine(of: slug)
            if case .offline(let since) = machine.health {
                let reconnecting = machine.retry?.attempt == .user
                let reason = machine.retry?.reason.map { " \($0)." } ?? ""
                AutomationMachineStrip(
                    dot: .quiet,
                    text: reconnecting
                        ? "Reconnecting to \(machine.name)…"
                        : "No connection to \(machine.name) since \(since).\(reason) \(entry.displayName) keeps "
                            + "running there; this is its state as of then.",
                    link: reconnecting ? nil : "Reconnect"
                ) { machines.machines.perform(.reconnect(machine.name)) }
            } else if let problem = machines.sandboxProblem(
                of: slug,
                agent: automation.agent,
                runsCommands: automation.runsCommands
            ) {
                AutomationMachineStrip(dot: .error, text: problem, link: "Fix on \(machine.name)…") {
                    machines.machines.perform(.fixSandbox(machine.name))
                }
            } else if let held = machines.keyProblem(of: slug) {
                AutomationMachineStrip(dot: .error, text: held.sentence, link: "Set key…") {
                    machines.setKey(of: held.connection, on: machine.name)
                }
            }
        }
    }

    // MARK: - Project

    /// Every project Drakkar knows, A–Z, and No project; the chosen one ticked.
    private var projectChoices: (projects: [ProjectChoice], pinned: ProjectChoice) {
        let app = model.app
        return AutomationsPage.projectChoices(known: app.knownProjects.all, chosen: automation.projectPath) { project in
            guard let repository = app.appWindows.project(at: project.root)?.repository, repository.isMultiRepo else {
                return nil
            }
            return "\(repository.projects.count) repositories"
        }
    }

    private var projectHint: String {
        guard let path = automation.projectPath else {
            return "Runs in its own folder. Asks which project when you take a result."
        }
        let root = URL(filePath: path, directoryHint: .isDirectory)
        if model.app.appWindows.project(at: root)?.repository.isMultiRepo == true {
            return "A folder, one project in Drakkar. The agent reads all its repositories."
        }
        // With servers, the project has a place on each machine: the automation reads the one on its own.
        if let machines = model.automationMachines, machines.showsWhere {
            let machine = machines.machine(of: slug)
            return "Reads the project's place on \(machine.kind == .thisMac ? "this Mac" : machine.name)."
        }
        let name = projectChoices.projects.first { $0.id == path }?.name ?? AutomationsPage.fallbackProjectName(path)
        return "Reads \(name) in its main folder, read only. Tasks go to its backlog."
    }

    /// The folder of the project's place on the server the automation runs on, `~` for its home: `~/projects/drakkar`;
    /// `nil` on this Mac.
    private var serverProjectFolder: String? {
        guard let path = automation.projectPath, let machine = model.automationMachines?.label(of: slug) else {
            return nil
        }
        return PathKey.tilde(path, home: model.app.machines.reached[machine.name]?.home)
    }

    private var projectRow: some View {
        let choices = projectChoices
        let chosen = choices.projects.first(where: \.isTicked) ?? choices.pinned
        return AutomationFieldRow(label: "Project") {
            SettingsSelect(
                options: [SettingsOption(id: chosen.id, label: chosen.name, note: chosen.note)],
                selected: chosen.id,
                fieldNote: serverProjectFolder,
                width: AutomationsMetrics.projectWidth,
                compact: true,
                ticksCurrent: true,
                isOpen: $projectMenuOpen,
                opensMenu: openProjects(under:),
                pick: { _ in }
            )
            .accessibilityLabel("Project")
            .accessibilityValue(chosen.name)
            AutomationHint(text: projectHint)
        }
    }

    /// Opens the projects under the field: the filter on top, a click picks one and closes.
    private func openProjects(under view: NSView?) {
        guard let view, let window = view.window else { return }
        model.openMenu = nil
        let fields = self
        let menu = ProjectChoiceMenu(
            mode: .single,
            width: FlowsSettingsMetrics.choiceListWidth,
            choices: { fields.projectChoices },
            onPick: { choice in
                fields.ui.actions.change(fields.slug) {
                    $0.projectPath = choice.id == AutomationsPage.noProjectID ? nil : choice.id
                }
            }
        )
        projectMenuOpen = true
        menu.show(in: window, anchor: view.convert(view.bounds, to: nil), placement: .belowLeading) {
            fields.projectMenuOpen = false
        }
    }

    // MARK: - When

    private enum WhenChoice: String, CaseIterable {
        case everyTenMinutes, everyHour, daily, weekdays, mondays, custom, manual

        init(_ schedule: AutomationSchedule) {
            switch schedule {
            case .manual: self = .manual
            case .everyTenMinutes: self = .everyTenMinutes
            case .everyHour: self = .everyHour
            case .daily: self = .daily
            case .weekdays: self = .weekdays
            case .mondays: self = .mondays
            case .custom: self = .custom
            }
        }

        var label: String {
            switch self {
            case .everyTenMinutes: "Every 10 minutes"
            case .everyHour: "Every hour"
            case .daily: "Every day at"
            case .weekdays: "Weekdays at"
            case .mondays: "Mondays at"
            case .custom: "Custom"
            case .manual: "Manual only"
            }
        }
    }

    private var time: AutomationTime? {
        switch automation.schedule {
        case .daily(let time), .weekdays(let time), .mondays(let time): time
        default: nil
        }
    }

    private func schedule(_ choice: WhenChoice) -> AutomationSchedule? {
        let time = time ?? AutomationsPage.defaultTime
        switch choice {
        case .everyTenMinutes: return .everyTenMinutes
        case .everyHour: return .everyHour
        case .daily: return time.map(AutomationSchedule.daily)
        case .weekdays: return time.map(AutomationSchedule.weekdays)
        case .mondays: return time.map(AutomationSchedule.mondays)
        case .manual: return .manual
        case .custom: return (try? AutomationCron(parsing: AutomationsPage.defaultCron)).map(AutomationSchedule.custom)
        }
    }

    private var whenOptions: [SettingsOption] {
        let current = WhenChoice(automation.schedule)
        return WhenChoice.allCases.map { choice in
            SettingsOption(
                id: choice.rawValue,
                label: choice == .custom && current != .custom ? "Custom…" : choice.label,
                isSeparated: choice == .mondays
            )
        }
    }

    private var isManual: Bool {
        if case .manual = automation.schedule { return true }
        return false
    }

    private var showsRunsWithDrakkarClosed: Bool {
        let whereToRunSaysIt = model.automationMachines?.showsWhere == true
        return !whereToRunSaysIt && !isManual && entry.isEnabled && model.app.automations.mode == .always
    }

    /// What the schedule does; while `Off` nothing runs by it, so no next run is promised.
    private var whenHint: String? {
        if isManual { return "Runs only with Run now." }
        if model.app.automations.mode == .off {
            if case .custom(let cron) = automation.schedule { return AutomationsPage.cronWords(cron) ?? "Cron format" }
            return nil
        }
        let now = Date()
        let server = model.automationMachines?.label(of: slug)
        var next = AutomationsPage.nextRun(of: automation, now: now)
        if let server, let shown = next {
            next =
                shown
                + AutomationsPage.serverClock(
                    of: automation,
                    now: now,
                    machine: server.name,
                    zone: model.automationMachines?.machines.details[server.name]?.timeZone
                )
        }
        let ending =
            switch (entry.isEnabled, server) {
            case (false, _): "."
            case (true, nil): ". If the Mac slept, it runs once on wake."
            case (true, let server?): ". If \(server.name) was down, it runs once when it's back."
            }
        if case .custom(let cron) = automation.schedule {
            let words = AutomationsPage.cronWords(cron) ?? "Cron format"
            let lowered = next.map { $0.prefix(1).lowercased() + $0.dropFirst() } ?? "none"
            return "\(words) · next: \(lowered)\(ending)"
        }
        return "Next: \(entry.isEnabled ? (next ?? "none") : "none, unchecked in the list")\(ending)"
    }

    private func setTime(_ text: String) -> Bool {
        guard let time = AutomationTime(text: text) else { return false }
        let schedule: AutomationSchedule
        switch automation.schedule {
        case .daily: schedule = .daily(time)
        case .weekdays: schedule = .weekdays(time)
        case .mondays: schedule = .mondays(time)
        default: return false
        }
        ui.actions.change(slug) { $0.schedule = schedule }
        return true
    }

    private func setCron(_ text: String) -> Bool {
        do throws(AutomationCronError) {
            let cron = try AutomationCron(parsing: text)
            cronProblem = nil
            ui.actions.change(slug) { $0.schedule = .custom(cron) }
            return true
        } catch {
            cronProblem = "Cron: \(error.message)"
            return false
        }
    }

    private func setMissed(_ text: String) -> Bool {
        guard let hours = Int(text), hours > 0 else { return false }
        ui.actions.change(slug) { $0.missedWithinHours = hours }
        return true
    }

    private var whenRow: some View {
        AutomationFieldRow(label: "When") {
            HStack(spacing: FlowsSettingsMetrics.controlGap) {
                select(
                    "When",
                    options: whenOptions,
                    selected: WhenChoice(automation.schedule).rawValue,
                    width: AutomationsMetrics.whenWidth,
                    listWidth: AutomationsMetrics.projectWidth
                ) { id in
                    guard let choice = WhenChoice(rawValue: id), let schedule = schedule(choice) else { return }
                    cronProblem = nil
                    ui.actions.change(slug) { $0.schedule = schedule }
                }
                if let time {
                    AutomationShortField(
                        value: time.text,
                        label: "Time",
                        width: AutomationsMetrics.timeWidth,
                        accepts: setTime
                    )
                }
                if case .custom(let cron) = automation.schedule {
                    AutomationShortField(
                        value: cron.text,
                        label: "Cron expression",
                        width: AutomationsMetrics.cronWidth,
                        keepsRefused: true,
                        accepts: setCron
                    )
                }
                missedField
            }
            .frame(minHeight: DesignTokens.Size.control)
            if let cronProblem {
                AutomationHint(text: cronProblem, color: Theme.Color.statusError)
            } else {
                if let whenHint { AutomationHint(text: whenHint) }
                if showsRunsWithDrakkarClosed {
                    AutomationHint(text: "Also runs while Drakkar is closed. Needs the Mac on and you logged in.")
                }
            }
        }
    }

    @ViewBuilder private var missedField: some View {
        let words = (isManual ? Theme.Color.textDisabled : Theme.Color.textBody).color
        Text("if missed, within").font(fonts.field).foregroundStyle(words).lineLimit(1).fixedSize()
            .padding(.leading, DesignTokens.Space.s4)
        AutomationShortField(
            value: "\(automation.missedWithinHours)",
            label: "Hours",
            width: AutomationsMetrics.missedWidth,
            alignment: .trailing,
            isEnabled: !isManual,
            accepts: setMissed
        )
        Text("h").font(fonts.field).foregroundStyle(words).fixedSize()
    }

    // MARK: - Scripts

    private static let noScript = ""

    private func scriptOptions(including chosen: String?) -> [SettingsOption] {
        var scripts = AutomationsPage.runnableScripts(in: files)
        if let chosen, !scripts.contains(chosen) { scripts.append(chosen) }
        let none = SettingsOption(id: Self.noScript, label: "None", isSeparated: !scripts.isEmpty)
        return [none] + scripts.map { SettingsOption(id: $0, label: $0) }
    }

    private var runFirstRow: some View {
        AutomationFieldRow(label: "Run first") {
            select(
                "Run first",
                options: scriptOptions(including: automation.runFirst),
                selected: automation.runFirst ?? Self.noScript,
                width: AutomationsMetrics.scriptWidth,
                monoLabels: automation.runFirst != nil
            ) { id in
                ui.actions.change(slug) {
                    $0.runFirst = id == Self.noScript ? nil : id
                }
            }
            AutomationHint(
                text: "A script that runs before the agent and spends no tokens. If it prints nothing, the agent does "
                    + "not start. For example, it prints new chat messages. It gets the previous run's time as "
                    + "$LAST_RUN."
            )
        }
    }

    private var runAfterRow: some View {
        AutomationFieldRow(label: "Run after") {
            select(
                "Run after",
                options: scriptOptions(including: automation.runAfter),
                selected: automation.runAfter ?? Self.noScript,
                width: AutomationsMetrics.scriptWidth,
                monoLabels: automation.runAfter != nil
            ) { id in
                ui.actions.change(slug) {
                    $0.runAfter = id == Self.noScript ? nil : id
                }
            }
            AutomationHint(text: runAfterHint)
        }
    }

    /// What Run after gets: the result, and the plain secrets turned on in Tools.
    private var runAfterHint: String {
        AutomationsPage.runAfterHint(secrets: automation.turnedOnSecrets)
    }

    // MARK: - Inbox and agent

    private var showRow: some View {
        AutomationFieldRow(label: "Show in Inbox") {
            select(
                "Show in Inbox",
                options: AutomationInboxRule.allCases.map {
                    SettingsOption(
                        id: $0.rawValue,
                        label: $0.title,
                        note: $0 == .whenSomethingToDo ? "default" : nil
                    )
                },
                selected: automation.showInInbox.rawValue,
                width: AutomationsMetrics.showWidth
            ) { id in
                guard let rule = AutomationInboxRule(rawValue: id) else { return }
                ui.actions.change(slug) { $0.showInInbox = rule }
            }
            AutomationHint(text: "Never: the result stays only in Runs. A failed run always lands in the Inbox.")
        }
    }

    private static let agentDefaultModel = ""

    private var agentModels: [AgentModel] { ui.actions.automations.models(of: automation.agent, forRow: slug) }

    private var modelOptions: [SettingsOption] {
        var options = agentModels.map { SettingsOption(id: $0.id, label: $0.label) }
        if let model = automation.model {
            if !options.contains(where: { $0.id == model }) { options.append(SettingsOption(id: model, label: model)) }
        } else {
            options.insert(SettingsOption(id: Self.agentDefaultModel, label: "Default"), at: 0)
        }
        return options
    }

    private func agents(onServer machine: MachineSummary) -> [AgentKind] {
        model.app.agentChoices(for: .automations, onServerNamed: machine.name)
    }

    /// The agents of the automation's machine, the automation's own always.
    private var agents: [AgentKind] {
        let choices = server.map(agents(onServer:)) ?? model.app.agentPrograms.choices(for: .automations)
        return choices.contains(automation.agent) ? choices : [automation.agent] + choices
    }

    private var server: MachineSummary? { model.automationMachines?.label(of: slug) }

    private func pick(agent: AgentKind) {
        guard agent != automation.agent else { return }
        lostModel = automation.model.map { id in
            LostModel(slug: slug, label: agentModels.first { $0.id == id }?.label ?? id)
        }
        ui.actions.change(slug) { $0 = $0.continued(by: agent) }
    }

    @ViewBuilder private var agentControl: some View {
        if agents.count > 1 {
            select(
                "Agent",
                options: agents.map { agent in
                    let isThere = server.map { agents(onServer: $0).contains(agent) } ?? true
                    return SettingsOption(
                        id: agent.rawValue,
                        label: agent.displayName,
                        note: isThere ? nil : server.map { "not on \($0.name)" },
                        isEnabled: isThere,
                        mark: agent
                    )
                },
                selected: automation.agent.rawValue,
                width: AutomationsMetrics.agentWidth,
                listWidth: AutomationsMetrics.whenWidth,
                opensAbove: true
            ) { id in
                if let agent = agents.first(where: { $0.rawValue == id }) { pick(agent: agent) }
            }
        } else {
            Text.agentMark(automation.agent, font: fonts.nsFont(DesignTokens.Text.row)).font(fonts.field)
            Text(automation.agent.displayName).font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
        }
    }

    private var agentRow: some View {
        AutomationFieldRow(label: "Agent") {
            HStack(spacing: FlowsSettingsMetrics.controlGap) {
                agentControl
                select(
                    "Model",
                    options: modelOptions,
                    selected: automation.model ?? Self.agentDefaultModel,
                    width: AutomationsMetrics.modelWidth,
                    listWidth: AutomationsMetrics.whenWidth,
                    opensAbove: agents.count > 1
                ) { id in
                    lostModel = nil
                    ui.actions.change(slug) { $0.model = id == Self.agentDefaultModel ? nil : id }
                }
            }
            .frame(minHeight: DesignTokens.Size.control)
            if let lost = lostModel, lost.slug == slug {
                AutomationHint(
                    text: "Model set to Default: \(lost.label) is not a model of \(automation.agent.displayName).",
                    color: Theme.Color.statusWaiting
                )
            }
        }
        .onDisappear { lostModel = nil }
        .task(id: [slug, automation.agent.rawValue]) {
            await ui.actions.automations.readModels(of: automation.agent, forRow: slug)
        }
    }

    // MARK: - Tasks at once

    private var tasksAtOnceRow: some View {
        AutomationFieldRow(label: "Tasks at once") {
            select(
                "Tasks at once",
                options: AutomationsPage.tasksAtOnceOptions,
                selected: "\(automation.tasksAtOnce)",
                width: AutomationsMetrics.tasksAtOnceWidth,
                listWidth: AutomationsMetrics.tasksAtOnceListWidth,
                // The last field of the page: a list of ten under it would run past the window's bottom.
                opensAbove: true
            ) { id in
                guard let count = Int(id) else { return }
                ui.actions.change(slug) { $0.tasksAtOnce = count }
            }
            AutomationHint(text: "Tasks this automation starts run this many at a time; the rest wait in the Inbox.")
        }
    }
}
