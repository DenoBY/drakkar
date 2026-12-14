import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Why a run of an automation starts.
enum AutomationRunTrigger: Sendable, Hashable, Codable {
    case schedule(firing: Date)
    case runNow
    /// The user answered its question: the session goes on with `prompt`.
    case resume(sessionID: String, prompt: String)
}

/// What one run starts from; a run in a process of its own reads it from its start file (`AutomationRunStart`).
struct AutomationRunContext: Sendable, Codable {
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
    /// The last of what the run printed, at least ``AutomationRunStore/keptOutputBytes`` of it: what its output file
    /// keeps once the run ended.
    var lastOutput = Data()
    /// How many bytes the run printed.
    var outputBytes = 0
    /// The environment it ran with, `nil` when it was not read.
    var environment: [String: String]?
}

/// The steps of one run: `Run first`, the agent, `Run after`, each after its own check of the folder.
struct AutomationRunSteps: Sendable {
    /// How much of a run's output is kept to show with a failure.
    private static let tailLimit = 4096
    private static let bytecodeVariable = "PYTHONDONTWRITEBYTECODE"
    /// The variable a script's `PATH` starts with, for the `ssh` of its connections.
    private static let sshFolderName = "bin"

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
        var budget: AutomationRunBudget
    }

    /// What the agent is told to do.
    private struct AgentTurn {
        var prompt: String
        var resumeSessionID: String?
    }

    let parts: AutomationRunnerParts
    let catalog: any AutomationCatalog
    let places: AutomationPlaces
    let runs: AutomationRunStore
    let inbox: InboxFolder

    /// Runs the steps; cancelling the task stops the one under way.
    ///
    /// The run's files stay: whoever settles the run removes them after its record (`AutomationRunEnd.removeFiles`).
    ///
    /// - Parameters:
    ///   - context: What the run starts from.
    ///   - budget: What the run has left of its limit, which each step's own timeout takes.
    ///   - onSession: Told the agent's session as soon as it is known.
    /// - Returns: How the steps ended.
    func perform(
        _ context: AutomationRunContext,
        budget: AutomationRunBudget,
        onSession: @escaping @Sendable (String) async -> Void
    ) async -> AutomationRunOutcome {
        var outcome = AutomationRunOutcome()
        do {
            try await run(context, budget: budget, into: &outcome, onSession: onSession)
        } catch StepEnd.nothingToDo {
            outcome.end = .nothingToDo
        } catch StepEnd.failed(let reason, let code) {
            outcome.end = Task.isCancelled ? .cancelled : .failed(reason: reason, code: code)
        } catch StepEnd.waits(let reason) {
            outcome.end = .waitsForAllow(reason: reason)
        } catch {
            outcome.end = .cancelled
        }
        return outcome
    }

    private func run(
        _ context: AutomationRunContext,
        budget: AutomationRunBudget,
        into outcome: inout AutomationRunOutcome,
        onSession: @escaping @Sendable (String) async -> Void
    ) async throws {
        var automation = try await checked(context, before: "This run", into: &outcome)
        try await checkReach(of: automation)
        var resume: (session: String, prompt: String)?
        if case .resume(let session, let prompt) = context.trigger { resume = (session, prompt) }

        let data = try await dataFolder(of: context)
        guard let shell = await parts.resolveEnvironment() else {
            throw StepEnd.failed(
                "Your shell's environment could not be read in time, so the run has no PATH. "
                    + "Check that your shell starts in under 5 seconds."
            )
        }
        let environment = shell.merging([Self.bytecodeVariable: "1"]) { _, new in new }
        outcome.environment = environment
        let place = Place(context: context, data: data, environment: environment, budget: budget)

        var firstOutput: String?
        if resume == nil {
            try writeLastRun(context, in: data)
            if automation.runFirst != nil {
                automation = try await checked(context, before: "Run first", into: &outcome)
            }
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
        switch await catalog.check(context.run.automationID, inFolder: context.slug) {
        case .ready(let automation, _, _):
            outcome.automation = automation
            return automation
        case .waitsForAllow:
            throw StepEnd.waits("\(context.name) changed during the run. \(step) did not run: it waits for Allow.")
        case .refused(let reason):
            throw StepEnd.failed(reason)
        }
    }

    /// Refuses the run when it takes a connection not bound to its project: nothing of it starts.
    private func checkReach(of automation: Automation) async throws {
        do throws(AutomationConnectionRefusal) {
            try await parts.connections.checkReach(of: automation)
        } catch {
            throw StepEnd.failed(error.description)
        }
    }

    private func dataFolder(of context: AutomationRunContext) async throws -> URL {
        do throws(AutomationStoreError) {
            return try await catalog.dataFolder(of: context.slug)
        } catch {
            throw StepEnd.failed(error.description)
        }
    }

    private func writeLastRun(_ context: AutomationRunContext, in data: URL) throws {
        let text = context.previousRun.map(Self.isoText) ?? ""
        let file = data.appending(path: "last-run.txt", directoryHint: .notDirectory)
        do {
            try StoredFile.write(Data(text.utf8), to: file, mode: 0o644)
        } catch {
            throw StepEnd.failed("\(file.path(percentEncoded: false)) can't be written: \(error.reason)")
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
        let secrets = try await secrets(of: automation, step: "Run first")
        let extra = try await scriptVariables(place, sshNames: await parts.connections.sshNames(of: automation))
        let result = try await runScript(
            script,
            place,
            environment: AutomationScriptEnvironment.variables(from: place.environment, sessions: parts.sessions)
                .merging(extra) { _, new in new }
                .merging(secrets.variables) { _, secret in secret },
            hiding: secrets.hidden.isEmpty ? nil : secrets,
            into: &outcome
        )
        guard result.status == 0 else {
            throw StepEnd.failed("Run first (\(script)) failed with status \(result.status).")
        }
        // What it prints goes into the agent's prompt, so a value it printed by mistake stays out.
        let printed = result.stdout.lossyUTF8
        let text = secrets.hiding(in: printed)
        guard !text.trimming(ScalarSet.whitespacesAndNewlines).isEmpty else { throw StepEnd.nothingToDo }
        return text
    }

    private func runAfter(
        _ script: String,
        _ place: Place,
        _ automation: Automation,
        into outcome: inout AutomationRunOutcome
    ) async throws {
        let secrets = try await secrets(of: automation, step: "Run after")
        var extra = try await scriptVariables(place, sshNames: await parts.connections.sshNames(of: automation))
        extra[AutomationScriptEnvironment.result] = runs.resultFile(of: place.context.run).path(percentEncoded: false)
        let variables = AutomationScriptEnvironment.variables(from: place.environment, sessions: parts.sessions)
            .merging(extra) { _, new in new }
        let result = try await runScript(
            script,
            place,
            environment: variables.merging(secrets.variables) { _, secret in secret },
            hiding: secrets.hidden.isEmpty ? nil : secrets,
            into: &outcome
        )
        guard result.status == 0 else {
            throw StepEnd.failed("Run after (\(script)) failed with status \(result.status).")
        }
    }

    /// Reads the plain secrets turned on, for a script or the agent.
    private func secrets(of automation: Automation, step: String) async throws -> AutomationScriptSecrets {
        do throws(AutomationConnectionRefusal) {
            return try await parts.connections.secrets(of: automation)
        } catch {
            throw StepEnd.failed("\(step): \(error.sentence)")
        }
    }

    private func scriptVariables(_ place: Place, sshNames: [String]) async throws -> [String: String] {
        let run = place.context.run
        var variables = [
            AutomationScriptEnvironment.lastRun: place.context.previousRun.map(Self.isoText) ?? "",
            AutomationScriptEnvironment.dataFolder: Self.plainPath(of: place.data),
            DrakkarEnvironment.automationRun: run.id.uuidString.lowercased(),
        ]
        guard !sshNames.isEmpty else { return variables }
        let bin = places.runFiles(of: run.id).appending(path: Self.sshFolderName, directoryHint: .isDirectory)
        do {
            try parts.connections.writeSSHCommand(for: sshNames, in: bin)
        } catch {
            throw StepEnd.failed("The ssh command for scripts could not be written: \(ErrorText.of(error))")
        }
        variables[AutomationScriptEnvironment.pathPrefix] = Self.plainPath(of: bin)
        return variables
    }

    /// Runs one of the folder's scripts in the folder, by the path Allow covered.
    private func runScript(
        _ script: String,
        _ place: Place,
        environment: [String: String],
        hiding secrets: AutomationScriptSecrets?,
        into outcome: inout AutomationRunOutcome
    ) async throws -> ProcessResult {
        let context = place.context
        var variables = environment
        if let bin = variables.removeValue(forKey: AutomationScriptEnvironment.pathPrefix) {
            variables["PATH"] = [bin, variables["PATH"]].compactMap { $0 }.joined(separator: ":")
        }
        let folder = places.automation(context.slug)
        let path = folder.appending(path: script, directoryHint: .notDirectory).path(percentEncoded: false)
        var request = Self.scriptRequest(path: path)
        request.currentDirectory = folder
        request.environment = variables
        request.inheritsEnvironment = false
        request.stopsProcessGroup = true
        request.timeout = Self.timeout(of: place.budget)

        var result = ProcessResult(status: -1)
        do {
            for try await event in parts.processes.stream(request) {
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
            throw StepEnd.failed("\(script) could not run: \(ErrorText.of(error))")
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
        outcome.outputBytes += chunk.count
        outcome.lastOutput.append(chunk)
        // Cut in halves: twice the kept part at most, without a copy for each piece.
        if outcome.lastOutput.count > 2 * AutomationRunStore.keptOutputBytes {
            outcome.lastOutput = Data(outcome.lastOutput.suffix(AutomationRunStore.keptOutputBytes))
        }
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
        let data = AutomationDisk.readRegularFile(atPath: file.path(percentEncoded: false), limit: 8 << 20)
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
        return AgentHeadlessRequest(
            folder: places.automation(place.context.slug),
            dataFolder: place.data,
            filesFolder: places.runFiles(of: run.id).appending(path: "agent", directoryHint: .isDirectory),
            prompt: turn.prompt,
            resumeSessionID: turn.resumeSessionID,
            mcpServers: try await servers(of: automation, run: run),
            tools: await parts.connections.tools(of: automation),
            project: automation.projectPath.map { URL(filePath: $0, directoryHint: .isDirectory) },
            model: automation.model,
            configuredProgram: await parts.agentPrograms()[automation.agent],
            environment: place.environment,
            secrets: try await secrets(of: automation, step: "The agent").variables,
            marks: [DrakkarEnvironment.automationRun: run.id.uuidString.lowercased()],
            timeout: Self.timeout(of: place.budget)
        )
    }

    private func runAgent(
        _ place: Place,
        _ automation: Automation,
        _ turn: AgentTurn,
        into outcome: inout AutomationRunOutcome,
        onSession: @escaping @Sendable (String) async -> Void
    ) async throws {
        guard let agent = parts.agents[automation.agent] else {
            throw StepEnd.failed("\(automation.agent.name) can't run automations in this version of Drakkar.")
        }
        let request = try await agentRequest(place, automation, turn)
        var final: AgentHeadlessResult?
        do {
            for try await event in agent.runHeadless(request) {
                switch event {
                case .started(let session):
                    outcome.sessionID = session
                    await onSession(session)
                case .output(let chunk):
                    keep(chunk, of: place.context.run, into: &outcome)
                case .finished(let result):
                    final = result
                case .text, .textDelta, .toolUse, .reading, .toolRefused:
                    break
                }
            }
        } catch let refusal as AgentHeadlessRefusal {
            throw StepEnd.failed(refusal.description)
        } catch ProcessError.timedOut {
            throw StepEnd.failed(Self.timeoutReason, code: RunFailureCode.timeout)
        } catch {
            throw StepEnd.failed("\(automation.agent.name) stopped: \(ErrorText.of(error))")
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
        do throws(AutomationConnectionRefusal) {
            return try await parts.connections.servers(of: automation, run: run.id)
        } catch {
            throw StepEnd.failed(error.description)
        }
    }

    /// The timeout of a step's process: what the run has left.
    ///
    /// The process's own clock stops while the Mac sleeps, as the budget's does.
    private static func timeout(of budget: AutomationRunBudget) -> Duration {
        max(.seconds(1), budget.remaining)
    }

    private static func plainPath(of folder: URL) -> String {
        let path = folder.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    /// Why a run was stopped at its limit.
    static let timeoutReason = "Stopped after 1 hour, the limit of a run."
}
