import DrakkarCore
import DrakkarModel
import Foundation

/// Why a run of an automation starts.
enum AutomationRunTrigger: Sendable, Hashable {
    case schedule(firing: Date)
    case runNow
    /// The user answered its question: the session goes on with `prompt`.
    case resume(sessionID: String, prompt: String)
}

/// What one run starts from.
struct AutomationRunContext: Sendable {
    var run: AutomationRun
    var slug: String
    var name: String
    var trigger: AutomationRunTrigger
    /// When it last ran before this, `nil` for never.
    var previousRun: Date?
}

/// How the steps of a run ended.
struct AutomationRunOutcome: Sendable {
    /// Where the steps stopped.
    enum End: Sendable, Hashable {
        case done
        /// `Run first` printed nothing, so the agent did not start.
        case nothingToDo
        /// `code` names the kind of failure, as the agent or ``RunFailureCode`` does; `nil` for one without a name.
        case failed(reason: String, code: String? = nil)
        /// The folder changed: the next step did not go, and the automation waits for Allow.
        case waitsForAllow(reason: String)
        /// The task was cancelled; who did it knows why.
        case cancelled
    }

    var end = End.done
    /// The settings of the last check, `nil` when the first one did not pass.
    var automation: Automation?
    var sessionID: String?
    var tokens: AutomationTokens?
    var isError = false
    var deniedTools: [String] = []
    var lastText: String?
    /// The end of what the run printed, in whole lines.
    var outputTail = Data()
    /// Whether the bytes that come next go on a line whose start ``outputTail`` lost.
    var tailIsCut = false
    /// The environment it ran with, `nil` when it was not read.
    var environment: [String: String]?
}

/// The scripts' side of a run's environment.
enum AutomationScriptEnvironment {
    /// The variable that tells a script when the automation last ran, empty for never.
    static let lastRun = "LAST_RUN"
    /// The variable that names the one folder a script may write.
    static let dataFolder = "DRAKKAR_DATA"
    /// The variable that names the file with the result, for `Run after`.
    static let result = "DRAKKAR_RESULT"

    /// Returns what a script gets of `environment`: the user's own, without Drakkar's variables, a session's, and
    /// what reads as a secret: a script gets secrets only by name, from its connection.
    static func variables(from environment: [String: String]) -> [String: String] {
        SessionEnvironment.cleaned(environment).filter { name, _ in
            !name.hasPrefix("DRAKKAR_")
                && !ShellEnvironment.appNames.contains(name)
                && !ShellEnvironment.appPrefixes.contains { name.hasPrefix($0) }
                && !SecretVariableName.matches(name)
        }
    }
}

/// The steps of one run: `Run first`, the agent, `Run after`, each after its own check of the folder.
struct AutomationRunSteps: Sendable {
    /// How much of a run's output is kept to show with a failure.
    private static let tailLimit = 4096
    private static let bytecodeVariable = "PYTHONDONTWRITEBYTECODE"

    private enum StepEnd: Error {
        case nothingToDo
        case failed(String, code: String? = nil)
        case waits(String)
    }

    /// What every step of a run works with.
    private struct Place {
        var context: AutomationRunContext
        var data: URL
        /// The user's environment, as the agent gets it; a script gets less.
        var environment: [String: String]
    }

    /// What the agent is told to do.
    private struct AgentTurn {
        var prompt: String
        var resumeSessionID: String?
    }

    let services: AutomationRunnerServices
    let places: AutomationPlaces
    let runs: AutomationRunStore
    let inbox: InboxFolder

    /// Runs the steps; cancelling the task stops the one under way.
    ///
    /// - Parameters:
    ///   - context: What the run starts from.
    ///   - onSession: Told the agent's session as soon as it is known.
    /// - Returns: How the steps ended.
    func perform(
        _ context: AutomationRunContext,
        onSession: @escaping @Sendable (String) async -> Void
    ) async -> AutomationRunOutcome {
        var outcome = AutomationRunOutcome()
        do {
            try await run(context, into: &outcome, onSession: onSession)
        } catch StepEnd.nothingToDo {
            outcome.end = .nothingToDo
        } catch StepEnd.failed(let reason, let code) {
            outcome.end = Task.isCancelled ? .cancelled : .failed(reason: reason, code: code)
        } catch StepEnd.waits(let reason) {
            outcome.end = .waitsForAllow(reason: reason)
        } catch {
            outcome.end = .cancelled
        }
        try? FileManager.default.removeItem(at: places.runFiles(of: context.run.id))
        return outcome
    }

    private func run(
        _ context: AutomationRunContext,
        into outcome: inout AutomationRunOutcome,
        onSession: @escaping @Sendable (String) async -> Void
    ) async throws {
        var automation = try await checked(context, before: "This run", into: &outcome)
        try await checkReach(of: automation)
        var resume: (session: String, prompt: String)?
        if case .resume(let session, let prompt) = context.trigger { resume = (session, prompt) }

        let data = try await dataFolder(of: context)
        guard let shell = await services.resolveEnvironment() else {
            throw StepEnd.failed(
                "Your shell's environment could not be read in time, so the run has no PATH. "
                    + "Check that your shell starts in under 5 seconds."
            )
        }
        let environment = shell.merging([Self.bytecodeVariable: "1"]) { _, new in new }
        outcome.environment = environment
        let place = Place(context: context, data: data, environment: environment)

        var firstOutput: String?
        if resume == nil {
            try writeLastRun(context, in: data)
            if let script = automation.runFirst {
                firstOutput = try await runFirst(script, place, automation, into: &outcome)
            }
        }
        let prompt = try readPrompt(context, resume: resume?.prompt, firstOutput: firstOutput)
        automation = try await checked(context, before: "The agent", into: &outcome)
        try Task.checkCancellation()
        let turn = AgentTurn(prompt: prompt, resumeSessionID: resume?.session)
        try await runAgent(place, automation, turn, into: &outcome, onSession: onSession)
        if !runs.wasReported(context.run), let text = outcome.lastText {
            try? runs.writeResult(text, of: context.run)
        }
        // After the last resume: the answer to a question this run asked continues its work.
        guard automation.runAfter != nil, !hasOpenQuestion(of: context.run) else { return }
        automation = try await checked(context, before: "Run after", into: &outcome)
        if let script = automation.runAfter {
            try await runAfter(script, place, automation, into: &outcome)
        }
    }

    // MARK: - Checks

    /// Reads the folder again and refuses the step when it is not what was allowed.
    private func checked(
        _ context: AutomationRunContext,
        before step: String,
        into outcome: inout AutomationRunOutcome
    ) async throws -> Automation {
        switch await services.catalog.check(context.run.automationID, inFolder: context.slug) {
        case .ready(let automation, _, _):
            outcome.automation = automation
            return automation
        case .waitsForAllow:
            throw StepEnd.waits("\(context.name) changed during the run. \(step) did not run: it waits for Allow.")
        case .refused(let reason):
            throw StepEnd.failed(reason)
        }
    }

    /// Refuses the run when it takes a connection of a folder bound to another project: nothing of it starts.
    private func checkReach(of automation: Automation) async throws {
        do throws(ConnectionRefusal) {
            try await AutomationAgentServers.checkReach(of: automation, connections: services.connections)
        } catch {
            throw StepEnd.failed(error.description)
        }
    }

    private func dataFolder(of context: AutomationRunContext) async throws -> URL {
        do throws(AutomationStoreError) {
            return try await services.catalog.dataFolder(of: context.slug)
        } catch {
            throw StepEnd.failed(error.description)
        }
    }

    private func writeLastRun(_ context: AutomationRunContext, in data: URL) throws {
        let text = context.previousRun.map(Self.isoText) ?? ""
        let file = data.appending(path: "last-run.txt", directoryHint: .notDirectory)
        do {
            try JSONFile.write(Data(text.utf8), to: file, permissions: 0o644)
        } catch {
            throw StepEnd.failed("\(file.path(percentEncoded: false)) can't be written: \(error)")
        }
    }

    private static func isoText(_ date: Date) -> String {
        date.formatted(.iso8601)
    }

    private func hasOpenQuestion(of run: AutomationRun) -> Bool {
        inbox.all().contains { item in
            guard item.runID == run.id, case .question(_, nil) = item.kind else { return false }
            return true
        }
    }

    // MARK: - Scripts

    private func runFirst(
        _ script: String,
        _ place: Place,
        _ automation: Automation,
        into outcome: inout AutomationRunOutcome
    ) async throws -> String {
        var sshNames = await sshNames(of: automation)
        let secrets = try await scriptSecrets(of: automation, step: "Run first", sshNames: &sshNames)
        let extra = try await scriptVariables(place, sshNames: sshNames)
        let result = try await runScript(
            script,
            place.context,
            environment: AutomationScriptEnvironment.variables(from: place.environment)
                .merging(extra) { _, new in new }
                .merging(Self.scriptValues(of: secrets)) { _, secret in secret },
            hiding: secrets,
            into: &outcome
        )
        guard result.status == 0 else {
            throw StepEnd.failed("Run first (\(script)) failed with status \(result.status).")
        }
        // What it prints goes into the agent's prompt, so a value it printed by mistake stays out.
        let printed = result.stdout.lossyUTF8
        let text = secrets?.hiding(in: printed) ?? printed
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw StepEnd.nothingToDo }
        return text
    }

    private func runAfter(
        _ script: String,
        _ place: Place,
        _ automation: Automation,
        into outcome: inout AutomationRunOutcome
    ) async throws {
        var sshNames = await sshNames(of: automation)
        let secrets = try await scriptSecrets(of: automation, step: "Run after", sshNames: &sshNames)
        var extra = try await scriptVariables(place, sshNames: sshNames)
        extra[AutomationScriptEnvironment.result] = runs.resultFile(of: place.context.run).path(percentEncoded: false)
        let values = Self.scriptValues(of: secrets)
        let variables = AutomationScriptEnvironment.variables(from: place.environment).merging(extra) { _, new in new }
        let result = try await runScript(
            script,
            place.context,
            environment: variables.merging(values) { _, secret in secret },
            hiding: secrets,
            into: &outcome
        )
        guard result.status == 0 else {
            throw StepEnd.failed("Run after (\(script)) failed with status \(result.status).")
        }
    }

    /// Reads the secrets of `secret_from` for a script; an SSH connection named there joins `sshNames`.
    private func scriptSecrets(
        of automation: Automation,
        step: String,
        sshNames: inout [String]
    ) async throws -> ConnectionSecretSet? {
        guard let name = automation.secretFrom else { return nil }
        do throws(ConnectionRefusal) {
            let connection = try await services.connections.allowedConnection(named: name)
            let secrets = try await services.connections.secrets.select(for: connection)
            if case .ssh = connection.kind, !sshNames.contains(name) { sshNames.append(name) }
            // A plain secret in a folder reaches scripts under its folder's env name, not its own.
            if connection.kind == .secret, let value = secrets.values[connection.shortName] {
                return ConnectionSecretSet(values: [ConnectionName.envName(of: connection.name): value])
            }
            return secrets
        } catch {
            throw StepEnd.failed("\(step): \(error)")
        }
    }

    /// What a script gets as env: the key of an SSH connection stays with Drakkar, the `ssh` in PATH uses it for it.
    private static func scriptValues(of secrets: ConnectionSecretSet?) -> [String: String] {
        (secrets?.values ?? [:]).filter { $0.key != ConnectionSecrets.sshKeyName }
    }

    /// The SSH connections turned on for the automation, which its scripts can reach through `ssh`.
    private func sshNames(of automation: Automation) async -> [String] {
        var names: [String] = []
        let folders = await services.connections.snapshot().folderNames
        for tool in automation.tools.compactMap({ AgentHeadlessTool(name: $0, folders: folders) }) {
            guard case .mcp(let server, _) = tool, server != AutomationInboxTools.serverName,
                !names.contains(server)
            else { continue }
            if let connection = try? await services.connections.allowedConnection(named: server),
                case .ssh = connection.kind
            {
                names.append(server)
            }
        }
        return names
    }

    private func scriptVariables(_ place: Place, sshNames: [String]) async throws -> [String: String] {
        let run = place.context.run
        var variables = [
            AutomationScriptEnvironment.lastRun: place.context.previousRun.map(Self.isoText) ?? "",
            AutomationScriptEnvironment.dataFolder: FilePaths.plainPath(of: place.data),
            DrakkarEnvironment.automationRun: run.id.uuidString.lowercased(),
        ]
        guard !sshNames.isEmpty else { return variables }
        let bin = places.runFiles(of: run.id).appending(path: "bin", directoryHint: .isDirectory)
        do {
            try SSHScriptWrapper.write(
                in: bin,
                connections: sshNames,
                program: services.program,
                supportFolder: places.folder
            )
        } catch {
            throw StepEnd.failed("The ssh command for scripts could not be written: \(error)")
        }
        variables[SSHScriptWrapper.pathPrefixVariable] = FilePaths.plainPath(of: bin)
        return variables
    }

    /// Runs one of the folder's scripts in the folder, by the path Allow covered.
    private func runScript(
        _ script: String,
        _ context: AutomationRunContext,
        environment: [String: String],
        hiding secrets: ConnectionSecretSet?,
        into outcome: inout AutomationRunOutcome
    ) async throws -> ProcessResult {
        var variables = environment
        if let bin = variables.removeValue(forKey: SSHScriptWrapper.pathPrefixVariable) {
            variables["PATH"] = [bin, variables["PATH"]].compactMap { $0 }.joined(separator: ":")
        }
        let folder = places.automation(context.slug)
        let path = folder.appending(path: script, directoryHint: .notDirectory).path(percentEncoded: false)
        var request = Self.scriptRequest(path: path)
        request.currentDirectory = folder
        request.environment = variables
        request.inheritsEnvironment = false
        request.stopsProcessGroup = true
        request.timeout = remainingTime(of: context.run)

        var result = ProcessResult(status: -1)
        do {
            for try await event in services.processes.stream(request) {
                switch event {
                case .stdout(let chunk):
                    result.stdout.append(chunk)
                    if secrets == nil { keep(chunk, of: context.run, into: &outcome) }
                case .stderr(let chunk):
                    result.stderr.append(chunk)
                    if secrets == nil { keep(chunk, of: context.run, into: &outcome) }
                case .exited(let status):
                    result.status = status
                }
            }
        } catch ProcessError.timedOut {
            throw StepEnd.failed(Self.timeoutReason, code: RunFailureCode.timeout)
        } catch {
            throw StepEnd.failed("\(script) could not run: \(error)")
        }
        try Task.checkCancellation()
        if let secrets {
            // Whole: a value cut in two by the pipe's chunks would pass by the hiding.
            let text = secrets.hiding(in: (result.stdout + result.stderr).lossyUTF8)
            keep(Data(text.utf8), of: context.run, into: &outcome)
        }
        return result
    }

    private static func scriptRequest(path: String) -> ProcessRequest {
        if FileManager.default.isExecutableFile(atPath: path) { return ProcessRequest(executable: path) }
        if path.lowercased().hasSuffix(".py") {
            return ProcessRequest(executable: "/usr/bin/env", arguments: ["python3", path])
        }
        return ProcessRequest(executable: "/bin/sh", arguments: [path])
    }

    private func keep(_ chunk: Data, of run: AutomationRun, into outcome: inout AutomationRunOutcome) {
        runs.appendOutput(chunk, of: run)
        outcome.outputTail.append(chunk)
        if outcome.outputTail.count > Self.tailLimit {
            let start = outcome.outputTail.endIndex - Self.tailLimit
            outcome.tailIsCut = outcome.tailIsCut || outcome.outputTail[start - 1] != UInt8(ascii: "\n")
            outcome.outputTail = Data(outcome.outputTail[start...])
        }
        // A piece of a line reads as nothing, and a piece of JSON as noise: the tail starts at a whole line.
        guard outcome.tailIsCut else { return }
        if let newline = outcome.outputTail.firstIndex(of: UInt8(ascii: "\n")) {
            outcome.outputTail = Data(outcome.outputTail[outcome.outputTail.index(after: newline)...])
            outcome.tailIsCut = false
        } else {
            outcome.outputTail = Data()
        }
    }

    // MARK: - The agent

    private func readPrompt(
        _ context: AutomationRunContext,
        resume: String?,
        firstOutput: String?
    ) throws -> String {
        if let resume { return resume }
        let file = places.automation(context.slug)
            .appending(path: AutomationFolderReader.promptFile, directoryHint: .notDirectory)
        let data = AutomationRequestFolder.readRegularFile(atPath: file.path(percentEncoded: false), limit: 8 << 20)
        guard let data, let prompt = String(bytes: data, encoding: .utf8) else {
            throw StepEnd.failed("\(AutomationFolderReader.promptFile) can't be read.")
        }
        guard let firstOutput else { return prompt }
        return "\(prompt)\n\nWhat Run first printed:\n\n\(firstOutput)"
    }

    private func agentRequest(_ place: Place, _ automation: Automation, _ turn: AgentTurn) async throws
        -> AgentHeadlessRequest
    {
        let run = place.context.run
        let folders = await services.connections.snapshot().folderNames
        return AgentHeadlessRequest(
            folder: places.automation(place.context.slug),
            dataFolder: place.data,
            filesFolder: places.runFiles(of: run.id).appending(path: "agent", directoryHint: .isDirectory),
            prompt: turn.prompt,
            resumeSessionID: turn.resumeSessionID,
            mcpServers: try await servers(of: automation, run: run),
            tools: AutomationAgentServers.tools(of: automation, folders: folders),
            project: automation.projectPath.map { URL(filePath: $0, directoryHint: .isDirectory) },
            model: automation.model,
            configuredProgram: await services.settings().agentPaths[automation.agent],
            environment: place.environment,
            marks: [DrakkarEnvironment.automationRun: run.id.uuidString.lowercased()],
            timeout: remainingTime(of: run)
        )
    }

    private func runAgent(
        _ place: Place,
        _ automation: Automation,
        _ turn: AgentTurn,
        into outcome: inout AutomationRunOutcome,
        onSession: @escaping @Sendable (String) async -> Void
    ) async throws {
        guard let adapter = services.adapters[automation.agent] else {
            throw StepEnd.failed("\(automation.agent.name) can't run automations in this version of Drakkar.")
        }
        let request = try await agentRequest(place, automation, turn)
        var final: AgentHeadlessResult?
        do {
            for try await event in adapter.runHeadless(request) {
                switch event {
                case .started(let session):
                    outcome.sessionID = session
                    await onSession(session)
                case .output(let chunk):
                    keep(chunk, of: place.context.run, into: &outcome)
                case .finished(let result):
                    final = result
                case .text, .toolUse, .toolRefused:
                    break
                }
            }
        } catch let refusal as AgentHeadlessRefusal {
            throw StepEnd.failed(refusal.description)
        } catch ProcessError.timedOut {
            throw StepEnd.failed(Self.timeoutReason, code: RunFailureCode.timeout)
        } catch {
            throw StepEnd.failed("\(automation.agent.name) stopped: \(error)")
        }
        try Task.checkCancellation()
        guard let final else {
            throw StepEnd.failed("\(automation.agent.name) ended without a result.")
        }
        try take(final, of: automation, turn: turn, into: &outcome)
    }

    private func take(
        _ final: AgentHeadlessResult,
        of automation: Automation,
        turn: AgentTurn,
        into outcome: inout AutomationRunOutcome
    ) throws {
        outcome.sessionID = final.sessionID ?? outcome.sessionID ?? turn.resumeSessionID
        outcome.tokens = final.tokens
        outcome.isError = final.isError
        outcome.deniedTools = final.permissionDenials
        outcome.lastText = final.lastText
        if final.isError {
            throw StepEnd.failed(
                final.failureReason ?? "\(automation.agent.name) reported a failure.",
                code: final.failureCode
            )
        }
    }

    private func servers(of automation: Automation, run: AutomationRun) async throws -> [AgentMCPServer] {
        do throws(ConnectionRefusal) {
            let servers = try await AutomationAgentServers.servers(
                of: automation,
                run: run.id,
                folder: places.folder,
                connections: services.connections,
                program: services.program
            )
            return AutomationAgentServers.labeling(
                servers,
                run: run.id.uuidString.lowercased(),
                program: services.program
            )
        } catch {
            throw StepEnd.failed(error.description)
        }
    }

    private func remainingTime(of run: AutomationRun) -> Duration {
        let spent = services.now().timeIntervalSince(run.startedAt)
        return max(.seconds(1), AutomationRunner.runLimit - .seconds(spent))
    }

    /// Why a run was stopped at its limit.
    static let timeoutReason = "Stopped after 1 hour, the limit of a run."
}
