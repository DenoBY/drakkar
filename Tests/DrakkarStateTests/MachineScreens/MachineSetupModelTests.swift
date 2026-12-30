import DrakkarModel
import DrakkarState
import DrakkarTestSupport
import Foundation
import Testing

@MainActor
private final class RecordingSetting: MachineSetting {
    var calls: [String] = []
    /// Whether the setup tells sudo asking no password: Fix on tries it first.
    var looksAtSudo = false
    /// Whether sudo asks no password on the server: Fix runs at once.
    var sudoWithoutPassword = false

    func fixWithoutPassword(_ requirement: ServerRequirement.Kind) async -> Bool {
        guard sudoWithoutPassword else { return false }
        calls.append("fix \(requirement.rawValue) without password")
        return true
    }

    func fix(_ requirement: ServerRequirement.Kind, sudoPassword: String) {
        calls.append("fix \(requirement.rawValue) \(sudoPassword)")
    }
    func checkAgain() { calls.append("check") }
    func install(_ agents: [AgentKind]) {
        calls.append("install " + agents.map(\.rawValue).joined(separator: " "))
    }
    func prepareSignIn(of agent: AgentKind, _ method: AgentSignInMethod?) {
        calls.append("prepare \(agent.rawValue) \(method?.rawValue ?? "none")")
    }
    func signIn(_ agent: AgentKind, _ method: AgentSignInMethod, secret: String) {
        calls.append("signIn \(agent.rawValue) \(method.rawValue) \(secret)")
    }
    func keepSync(of agent: AgentKind, instructions: Bool, connections: Bool) {
        calls.append("sync \(agent.rawValue) \(instructions) \(connections)")
    }
    func checkAccess(_ hosting: String) { calls.append("access \(hosting)") }
    func setIdentity(name: String, email: String) { calls.append("identity \(name) \(email)") }
    func addProject(_ name: String) { calls.append("add \(name)") }
    func close() { calls.append("close") }
}

/// Records what the setup card asks of whoever shows it.
@MainActor
private final class RecordingCard: MachineSetupOpeningDelegate, MachineSetupDelegate {
    var asked: [String] = []

    func close(_ opening: MachineSetupOpening) { asked.append("close") }
    func retry(_ opening: MachineSetupOpening) { asked.append("retry") }
    func setupClosed(_ setup: MachineSetupModel) { asked.append("setup closed") }
    func setupCancelled(_ setup: MachineSetupModel) { asked.append("setup cancelled") }
    func setup(_ setup: MachineSetupModel, opensInTab command: String) { asked.append("tab \(command)") }
    func setupPicksAnotherProject(_ setup: MachineSetupModel) { asked.append("another project") }
}

@MainActor
struct MachineSetupModelTests {
    fileprivate let setting = RecordingSetting()
    fileprivate let card = RecordingCard()

    func model(blocking: Bool = false, agents: [AgentKind] = [.claude]) -> MachineSetupModel {
        let model = MachineSetupModel(
            machine: "dev-4",
            subtitle: "deploy@dev-4 · Ubuntu 24.04 · x86_64",
            requirements: [
                ServerRequirement(.system, .met, title: "Linux x86_64"),
                ServerRequirement(.memory, blocking ? .blocking : .met, title: "Memory"),
                ServerRequirement(
                    .linger,
                    .warning,
                    title: "Linger is off",
                    command: "sudo loginctl enable-linger deploy",
                    fixedTitle: "Linger is on"
                ),
            ],
            agents: agents,
            setting: setting
        )
        model.installItems =
            [InstallItem("Install Drakkar on the server", detail: "0.1.0", progress: .done)]
            + agents.map { InstallItem("Install \($0.productName)", progress: .done, agent: $0) }
        model.hostings = [GitHosting(host: "github.com", projects: ["drakkar", "meridian"])]
        model.projects = [SetupProjectChoice(name: "drakkar", origin: "github.com:me/drakkar", note: "")]
        return model
    }

    @Test func theCardLoadsThenShowsTheSetupAndAFailureTriesAgain() {
        let opening = MachineSetupOpening(machine: "dev-4", subtitle: "deploy@dev-4", delegate: card)
        #expect(opening.model == nil && opening.failure == nil)
        #expect(opening.hints.map(\.action) == ["close"])
        // Try again only after a failure.
        opening.retry()
        #expect(card.asked.isEmpty)
        opening.failed("ssh: connect to host dev-4 port 22: Connection refused")
        #expect(opening.failure == "ssh: connect to host dev-4 port 22: Connection refused")
        #expect(opening.hints.map(\.action) == ["try again", "close"])
        opening.retry()
        #expect(opening.failure == nil && card.asked == ["retry"])
        opening.close()
        #expect(card.asked == ["retry", "close"])
        // Once the setup came, Esc and Close are the setup's own.
        let model = model()
        opening.loaded(model)
        #expect(opening.model === model)
        model.delegate = card
        opening.close()
        #expect(card.asked == ["retry", "close", "setup closed"])
    }

    @Test func resumedAtGitAccessTheEarlierStepsArePassedAndContinueGoesOn() {
        let model = model()
        model.signIn(of: .claude)?.signedIn = AgentSignedIn(account: "me", method: .account)
        model.resume(at: .git)
        #expect(model.step == .git)
        #expect(model.steps.filter(model.isPassed) == [.requirements, .install, .signIn(.claude)])
        #expect(model.canOpen(.requirements) && model.canOpen(.project) && model.canOpen(.done))
        model.commitName = "Novak.J"
        model.commitEmail = "deno@example.com"
        model.confirm()
        #expect(setting.calls == ["identity Novak.J deno@example.com", "access github.com"])
        #expect(model.step == .project)
    }

    @Test func aBlockingRequirementKeepsInstallOffAndWarningsDoNot() {
        #expect(!model(blocking: true).canConfirm)
        let model = model()
        #expect(model.canConfirm)
        #expect(model.actionTitle == "Install")
        #expect(model.unmet.map(\.kind) == [.linger])
    }

    @Test func installRunsOnceAndContinueWaitsForIt() {
        let model = model()
        model.installItems = [InstallItem("Install Claude Code", progress: .running(0.5), agent: .claude)]
        model.confirm()
        #expect(model.step == .install)
        #expect(setting.calls == ["install claude"])
        #expect(!model.canConfirm)
        #expect(KeyHint.line(model.hints) == "Esc close")
        model.installItems[0].progress = .done
        model.confirm()
        #expect(model.step == .signIn(.claude))
    }

    @Test func continueOfInstallWaitsForWhoIsSignedIn() {
        let model = model()
        model.isLookingAtSignIns = true
        model.confirm()
        #expect(model.step == .install && model.isInstalled && !model.canConfirm)
        model.confirm()
        #expect(model.step == .install)
        model.isLookingAtSignIns = false
        model.confirm()
        #expect(model.step == .signIn(.claude))
    }

    @Test(arguments: AgentKind.agents)
    func aSignInTheServerHadAlreadySyncsNothingBeforeContinue(agent: AgentKind) {
        let model = model(agents: [agent])
        model.resume(at: .signIn(agent))
        model.signedIn(agent, AgentSignedIn(account: "me@example.com", method: .account))
        #expect(model.step == .signIn(agent) && model.actionTitle == "Continue" && model.canConfirm)
        #expect(!setting.calls.contains { $0.hasPrefix("sync") })
        #expect(model.asksToSyncConnections(at: agent))
        model.syncConnections = false
        model.confirm()
        #expect(setting.calls.contains("sync \(agent.rawValue) true false"))
        #expect(model.step == .git)
    }

    @Test func fixAsksTheSudoPasswordOnceRunsAndTicksTheLine() {
        let model = model()
        model.askToFix(.linger)
        #expect(model.requirements[2].fix == .password)
        model.runFix(.linger)
        #expect(setting.calls.isEmpty)
        model.sudoPassword = "pw"
        model.runFix(.linger)
        #expect(setting.calls == ["fix linger pw"])
        #expect(model.sudoPassword.isEmpty)
        #expect(model.requirements[2].fix == .running)
        // Install waits for the fix: the two would run on the server at once.
        #expect(!model.canConfirm)
        model.fixed(.linger)
        #expect(model.canConfirm)
        #expect(model.requirements[2].title == "Linger is on")
        #expect(model.requirements[2].verdict == .met)
        model.askToFix(.linger)
        model.fixed(.linger, failure: "not in sudoers")
        #expect(model.requirements[2].fix == .failed("not in sudoers"))
    }

    @Test func signInNeedsTheSecretAndMovesOnOnceSignedIn() throws {
        let model = model()
        let signIn = try #require(model.signIn(of: .claude))
        model.confirm()
        model.confirm()
        #expect(model.actionTitle == "Sign in")
        #expect(!model.canConfirm)
        signIn.method = .token
        #expect(setting.calls.last == "prepare claude token")
        signIn.secret = " sk-ant-oat01-x "
        model.confirm()
        #expect(setting.calls.last == "signIn claude token sk-ant-oat01-x")
        #expect(model.step == .signIn(.claude))
        // The pasted token stays while the server answers; the button waits.
        #expect(signIn.secret == " sk-ant-oat01-x " && signIn.isSigningIn)
        #expect(model.actionTitle == "Signing in…" && !model.canConfirm)
        model.signInFailed(.claude, .words("Invalid token"))
        #expect(signIn.failure == .words("Invalid token"))
        #expect(!signIn.isSigningIn && model.canConfirm && signIn.secret == " sk-ant-oat01-x ")
        model.syncConnections = false
        model.confirm()
        model.signedIn(.claude, AgentSignedIn(account: "me@example.com", method: .token))
        #expect(signIn.failure == nil && signIn.secret.isEmpty && !signIn.isSigningIn)
        #expect(setting.calls.suffix(2) == ["sync claude true false", "prepare claude none"])
        #expect(model.step == .git)
        model.commitName = " Me "
        model.commitEmail = "me@example.com"
        model.confirm()
        #expect(setting.calls.contains("identity Me me@example.com"))
        model.close()
        #expect(setting.calls.last == "close")
    }

    @Test func aSignInFoundIsKeptOrChanged() throws {
        let model = model()
        let signIn = try #require(model.signIn(of: .claude))
        signIn.signedIn = AgentSignedIn(account: "me@example.com", method: .account)
        model.confirm()
        model.confirm()
        #expect(!signIn.choosesWay)
        #expect(model.actionTitle == "Continue")
        signIn.change()
        #expect(signIn.choosesWay)
        #expect(model.actionTitle == "Sign in")
        signIn.keep()
        model.confirm()
        #expect(model.step == .git)
    }

    @Test func stepsReachedOpenByAClickAndBackGoesBack() {
        let model = model()
        #expect(!model.canOpen(.install))
        model.signIn(of: .claude)?.signedIn = AgentSignedIn(account: "me", method: .account)
        model.confirm()
        model.confirm()
        model.confirm()
        #expect(model.step == .git)
        #expect(model.hasBack)
        #expect(model.isPassed(.requirements))
        model.open(.requirements)
        #expect(model.step == .requirements)
        #expect(model.canOpen(.git))
        model.open(.git)
        model.back()
        #expect(model.step == .signIn(.claude))
    }

    @Test func gitAccessIsCheckedPerHostingAndCanWait() {
        let model = model()
        model.signIn(of: .claude)?.signedIn = AgentSignedIn(account: "me", method: .account)
        model.confirm()
        model.confirm()
        model.confirm()
        model.checkAccess("github.com")
        #expect(model.hostings[0].access == .checking)
        #expect(setting.calls.last == "access github.com")
        model.accessChecked("github.com", .denied("Permission denied (publickey)"))
        #expect(model.skipTitle == "Skip")
        model.skip()
        #expect(model.step == .project)
    }

    @Test("The sync of an agent's instructions names every folder they come from, and what stays")
    func instructionsNote() {
        #expect(
            AgentSignInModel(.claude, setting: nil).instructionsNote
                == "CLAUDE.md, skills, agents and commands from this Mac's ~/.claude. "
                + "Sign-in, history and settings.json stay separate."
        )
        #expect(
            AgentSignInModel(.codex, setting: nil).instructionsNote
                == "AGENTS.md and skills from this Mac's ~/.codex and ~/.agents/skills. "
                + "Sign-in, history and config.toml stay separate."
        )
    }

    @Test("Continue on Git access checks the hostings not checked yet: a key added there ticks the step")
    func continueChecksTheHostings() {
        let model = model()
        model.signIn(of: .claude)?.signedIn = AgentSignedIn(account: "me", method: .account)
        for _ in 0..<3 { model.confirm() }
        #expect(model.step == .git)
        model.confirm()
        #expect(model.step == .project)
        #expect(model.hostings.allSatisfy { $0.access == .checking })
        #expect(setting.calls.contains { $0.hasPrefix("access ") })
        #expect(!model.isSkipped(.git))
        let host = model.hostings[0].host
        model.accessChecked(host, .keyAccepted)
        #expect(model.isPassed(.git))
    }

    @Test func theFirstProjectGoesOnAndTheSetupIsDone() {
        let model = model()
        model.signIn(of: .claude)?.signedIn = AgentSignedIn(account: "me", method: .account)
        for _ in 0..<4 { model.confirm() }
        #expect(model.step == .project)
        #expect(!model.canConfirm)
        model.pickedProject = "drakkar"
        #expect(model.actionTitle == "Add drakkar…")
        model.confirm()
        #expect(setting.calls.last == "add drakkar")
        model.placed("drakkar", path: "~/projects/drakkar")
        #expect(model.step == .done)
        #expect(model.actionTitle == "Done")
        #expect(model.hints.map(\.action) == ["done", "close"])
        // Git access was left unchecked: no hosting took the key, so it has no tick.
        #expect(model.steps.filter(model.isPassed) == [.requirements, .install, .signIn(.claude), .project])
        model.accessChecked("github.com", .keyAccepted)
        #expect(model.steps.filter(model.isPassed) == [.requirements, .install, .signIn(.claude), .git, .project])
        model.delegate = card
        model.confirm()
        #expect(setting.calls.last == "close")
        #expect(card.asked == ["setup closed"])
    }

    @Test func skippingTheProjectEndsTheSetup() {
        let model = model()
        model.signIn(of: .claude)?.signedIn = AgentSignedIn(account: "me", method: .account)
        for _ in 0..<4 { model.confirm() }
        model.skip()
        #expect(model.step == .done)
    }

    @Test func skippedOptionalStepsHaveNoTick() {
        let model = model()
        model.signIn(of: .claude)?.signedIn = AgentSignedIn(account: "me", method: .account)
        model.confirm()
        model.confirm()
        model.confirm()
        model.accessChecked("github.com", .denied("Permission denied (publickey)"))
        model.skip()
        model.skip()
        #expect(model.step == .done)
        #expect(model.steps.filter(model.isPassed) == [.requirements, .install, .signIn(.claude)])
        #expect(!model.isDone(.git) && !model.isDone(.project))
        // A project the server had before the card opened counts.
        model.projectsThere = ["drakkar"]
        #expect(model.isPassed(.project) && !model.isSkipped(.project))
    }

    @Test func anotherProjectEndsTheSetupAndShowsWelcome() {
        let model = model()
        model.delegate = card
        model.signIn(of: .claude)?.signedIn = AgentSignedIn(account: "me", method: .account)
        for _ in 0..<4 { model.confirm() }
        model.pickedProject = MachineSetupModel.anotherProject
        #expect(model.actionTitle == "Continue")
        model.confirm()
        #expect(model.step == .done)
        #expect(card.asked == ["another project"])
        #expect(!setting.calls.contains { $0.hasPrefix("add") })
    }

    @Test func cancelSetupShowsOnEveryStepButDoneOfASetupNotFinished() {
        let model = model()
        model.delegate = card
        // A server set up before: the card fixes one step, Remove machine takes the server away.
        #expect(!model.hasCancelSetup)
        model.cancelSetup()
        #expect(card.asked.isEmpty)
        model.offersCancel = true
        for step in model.steps where step != .done {
            model.resume(at: step)
            #expect(model.hasCancelSetup, "\(step)")
        }
        model.cancelSetup()
        #expect(card.asked == ["setup cancelled"])
        model.resume(at: .done)
        #expect(!model.hasCancelSetup)
        #expect(setting.calls == ["prepare claude account", "prepare claude none"])
    }

    @Test(arguments: AgentKind.agents)
    func aSecretPastedForOneWayIsDroppedWhenTheWayChanges(agent: AgentKind) throws {
        let signIn = try #require(model(agents: [agent]).signIn(of: agent))
        signIn.method = .apiKey
        signIn.secret = "sk-x"
        signIn.method = .account
        #expect(signIn.secret.isEmpty)
    }

    @Test func oneSudoPromptIsOpenAtATime() {
        let model = model()
        model.requirements.append(ServerRequirement(.sandbox, .warning, title: "bubblewrap is missing", command: "b"))
        model.askToFix(.linger)
        model.askToFix(.sandbox)
        #expect(model.requirements.map(\.fix) == [.none, .none, .none, .password])
    }

    @Test func gitProjectAndTheLastStepOpenOnlyOnceTheRequiredStepsAreDone() {
        let model = model()
        model.signIn(of: .claude)?.signedIn = AgentSignedIn(account: "me", method: .account)
        model.confirm()
        model.confirm()
        // At Claude sign-in: the steps passed open, the rest are greyed.
        #expect(model.step == .signIn(.claude))
        #expect(model.canOpen(.requirements) && model.canOpen(.install))
        for step in [SetupStep.git, .project, .done] {
            #expect(!model.canOpen(step) && model.isLocked(step), "\(step)")
        }
        model.open(.done)
        #expect(model.step == .signIn(.claude))
        model.confirm()
        // Signed in: any of them opens, The server is ready too.
        #expect(model.step == .git)
        #expect(model.canOpen(.project) && model.canOpen(.done))
        #expect(model.steps.allSatisfy { !model.isLocked($0) })
        model.open(.done)
        #expect(model.step == .done)
        #expect(model.actionTitle == "Done" && !model.hasBack && model.skipTitle == nil)
    }

    @Test func onlyWhatIsDoneIsTickedAndAnOptionalStepLeftUndoneIsSkipped() {
        let model = model()
        model.signIn(of: .claude)?.signedIn = AgentSignedIn(account: "me", method: .account)
        for _ in 0..<3 { model.confirm() }
        #expect(model.step == .git)
        #expect(!model.isSkipped(.git) && !model.isSkipped(.project))
        // Left without a hosting that took the key: skipped, no tick.
        model.skip()
        #expect(model.isSkipped(.git) && !model.isPassed(.git))
        #expect(!model.isSkipped(.project))
        // The last step reached: First project, not done, is skipped too.
        model.open(.done)
        #expect(model.isSkipped(.project) && !model.isPassed(.project))
        #expect(!model.isPassed(.done))
        // A hosting that takes the key later ticks Git access.
        model.accessChecked("github.com", .fetchAndPush)
        #expect(model.isPassed(.git) && !model.isSkipped(.git))
        // Continue setup… at First project: Git access, not done, counts as skipped.
        let resumed = self.model()
        resumed.signIn(of: .claude)?.signedIn = AgentSignedIn(account: "me", method: .account)
        resumed.resume(at: .project)
        #expect(resumed.isSkipped(.git) && !resumed.isSkipped(.project))
        #expect(resumed.steps.filter(resumed.isPassed) == [.requirements, .install, .signIn(.claude)])
    }

    @Test func aCardOfOneTaskHasNoStepsAndDoneOnlyCloses() {
        let model = model()
        model.delegate = card
        model.openCard(.gitAccess)
        #expect(model.task == .gitAccess)
        #expect(model.steps.allSatisfy { !model.canOpen($0) })
        #expect(KeyHint.line(model.taskHints) == "Esc close")
        model.finish()
        #expect(card.asked == ["setup closed"] && setting.calls == ["close"])
        #expect(SetupTask.gitAccess.title(on: "dev-1") == "Git access")
        #expect(SetupTask.gitAccess.subtitle(on: "dev-1") == "dev-1")
        #expect(SetupTask.signIn(.codex).title(on: "dev-1") == "Codex sign-in")
        #expect(SetupTask.addProject.title(on: "dev-1") == "Add a project to dev-1")
        #expect(SetupTask.fix(.sandbox).title(on: "dev-1") == "Fix on dev-1")
        #expect(SetupTask.fix(.sandbox).subtitle(on: "dev-1") == nil)
    }

    @Test func commitsAsSavesOnDoneAndEscCancels() {
        let model = model()
        model.commitName = "Novak.J"
        model.commitEmail = "deno@example.com"
        model.openCard(.commits)
        #expect(KeyHint.line(model.taskHints) == "↵ done · Esc cancel")
        // Esc: the card closes and the server's git keeps its own.
        model.commitName = "Other"
        model.close()
        #expect(setting.calls == ["close"])
        // An empty email: Done waits.
        model.commitEmail = " "
        #expect(!model.canFinish)
        model.finish()
        #expect(setting.calls == ["close"])
        model.commitEmail = " o@example.com "
        model.confirm()
        #expect(setting.calls == ["close", "identity Other o@example.com", "close"])
    }

    @Test func theSignInCardShowsTheWaysSignsInAndStays() throws {
        let model = model()
        let signIn = try #require(model.signIn(of: .claude))
        signIn.signedIn = AgentSignedIn(account: "me@example.com", method: .token)
        model.openCard(.signIn(.claude))
        #expect(signIn.choosesWay && signIn.method == .token)
        #expect(setting.calls.last == "prepare claude token")
        signIn.secret = " sk-ant-oat01-y "
        model.confirm()
        #expect(setting.calls.last == "signIn claude token sk-ant-oat01-y")
        model.signedIn(.claude, AgentSignedIn(account: "me@example.com", method: .token))
        // No setup moves on, nothing synced: the card stays, saying so.
        #expect(model.task == .signIn(.claude) && model.step == .requirements)
        #expect(signIn.signedInNow && signIn.choosesWay)
        #expect(!setting.calls.contains { $0.hasPrefix("sync") })
    }

    @Test func addOfTheProjectCardHandsOverToAddTo() {
        let model = model()
        model.projectsThere = ["backend"]
        model.openCard(.addProject)
        model.add("drakkar")
        #expect(setting.calls == ["add drakkar"])
    }

    @Test func fixOnRunsAtOnceWhereSudoAsksNoPasswordElseAsksIt() async {
        setting.looksAtSudo = true
        let model = model()
        model.openCard(.fix(.linger))
        #expect(model.requirements[2].fix == .running)
        #expect(await eventually { model.requirements[2].fix == .password })
        #expect(setting.calls.isEmpty)
        setting.sudoWithoutPassword = true
        let other = self.model()
        other.openCard(.fix(.linger))
        #expect(await eventually { setting.calls == ["fix linger without password"] })
        #expect(other.requirements[2].fix == .running)
        // A requirement met has nothing to run.
        let met = self.model()
        met.openCard(.fix(.system))
        #expect(met.requirements[0].fix == .none)
    }

    @Test("Each agent chosen has its own sign-in step; the last one chosen cannot be unticked")
    func stepsOfSeveralAgents() {
        let model = model(agents: [.claude, .codex])
        let both: [SetupStep] = [
            .requirements, .install, .signIn(.claude), .signIn(.codex), .git, .project, .done,
        ]
        #expect(model.steps == both)
        // The one question of the server is asked where the user first signs in, and moves on with a skipped sign-in.
        #expect(model.asksToSyncConnections(at: .claude) && model.asksToSyncConnections(at: .codex))
        model.signIn(of: .claude)?.signedIn = AgentSignedIn(account: "me@example.com", method: .account)
        #expect(model.asksToSyncConnections(at: .claude) && !model.asksToSyncConnections(at: .codex))
        model.toggle(.claude)
        #expect(model.agents == [.codex])
        #expect(model.steps == [.requirements, .install, .signIn(.codex), .git, .project, .done])
        #expect(model.asksToSyncConnections(at: .codex))
        model.toggle(.codex)
        #expect(model.agents == [.codex])
        model.toggle(.claude)
        #expect(model.agents == [.claude, .codex] && model.steps == both)
    }

    @Test("An agent whose install failed has no sign-in step and does not hold the others")
    func failedInstallOfOneAgent() {
        let model = model(agents: [.claude, .codex])
        model.installItems[2].progress = .failed("npm did not answer")
        #expect(model.isInstalled)
        #expect(model.steps == [.requirements, .install, .signIn(.claude), .git, .project, .done])
        model.installItems[1].progress = .failed("claude.ai did not answer")
        #expect(!model.isInstalled)
    }

    @Test("Skip of a sign-in shows while another agent is signed in or still to come, and not on the last chance")
    func skipOfASignIn() {
        let model = model(agents: [.claude, .codex])
        model.resume(at: .signIn(.claude))
        #expect(model.skipTitle == "Skip" && model.skipTip == nil)
        model.skip()
        #expect(model.step == .signIn(.codex))
        #expect(model.isSkipped(.signIn(.claude)) && !model.isPassed(.signIn(.claude)))
        #expect(model.skipTitle == nil)
        model.skip()
        #expect(model.step == .signIn(.codex))

        model.signIn(of: .claude)?.signedIn = AgentSignedIn(account: "me", method: .account)
        #expect(model.skipTitle == "Skip")
        #expect(model.skipTip == "Claude is signed in: the server works without Codex")
        model.skip()
        #expect(model.step == .git)
        #expect(model.isSkipped(.signIn(.codex)) && model.isPassed(.signIn(.claude)))
    }

    @Test(
        "A sign-in that shows a code has no button until it fails, then Try again asks again; signed in, it goes on",
        arguments: AgentKind.agents.filter { $0 != .claude }
    )
    func signInWithACode(agent: AgentKind) throws {
        let model = model(agents: [.claude, agent])
        let signIn = try #require(model.signIn(of: agent))
        model.resume(at: .signIn(agent))
        let asks = "prepare \(agent.rawValue) account"
        #expect(setting.calls == [asks])
        #expect(!model.canConfirm)
        model.confirm()
        #expect(setting.calls == [asks])

        signIn.code = AgentSignInCode("ABCD-1234", page: "https://example.com/device", expiresAt: .distantFuture)
        model.signInFailed(agent, .refusedServer("The maker refused this server (403)"))
        #expect(signIn.isRefused && signIn.code == nil)
        #expect(model.actionTitle == "Try again" && model.canConfirm)
        model.confirm()
        #expect(setting.calls == [asks, asks])
        #expect(signIn.failure == nil && !model.canConfirm)

        signIn.code = AgentSignInCode("EFGH-5678", page: "https://example.com/device", expiresAt: .distantFuture)
        model.signedIn(agent, AgentSignedIn(account: "me@example.com", method: .account))
        #expect(model.step == .git)
        #expect(
            setting.calls.suffix(2) == ["sync \(agent.rawValue) true true", "prepare \(agent.rawValue) none"]
        )
    }
}
