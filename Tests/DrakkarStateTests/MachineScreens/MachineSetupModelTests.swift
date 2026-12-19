import DrakkarState
import DrakkarTestSupport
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
    func install() { calls.append("install") }
    func prepareSignIn(_ method: ClaudeSignInMethod?) { calls.append("prepare \(method?.rawValue ?? "none")") }
    func signIn(_ method: ClaudeSignInMethod, secret: String) { calls.append("signIn \(method.rawValue) \(secret)") }
    func keepSync(instructions: Bool, connections: Bool) { calls.append("sync \(instructions) \(connections)") }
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

    func model(blocking: Bool = false) -> MachineSetupModel {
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
            setting: setting
        )
        model.installItems = [InstallItem("Install Drakkar on the server", detail: "0.1.0", progress: .done)]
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
        model.resume(at: .git)
        #expect(model.step == .git)
        #expect(SetupStep.listed.filter(model.isPassed) == [.requirements, .install, .signIn])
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
        model.installItems = [InstallItem("Install Claude Code", progress: .running(0.5))]
        model.confirm()
        #expect(model.step == .install)
        #expect(setting.calls == ["install"])
        #expect(!model.canConfirm)
        #expect(KeyHint.line(model.hints) == "Esc close")
        model.installItems[0].progress = .done
        model.confirm()
        #expect(model.step == .signIn)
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

    @Test func signInNeedsTheSecretAndMovesOnOnceSignedIn() {
        let model = model()
        model.confirm()
        model.confirm()
        #expect(model.actionTitle == "Sign in")
        #expect(!model.canConfirm)
        model.method = .token
        #expect(setting.calls.last == "prepare token")
        model.signInSecret = " sk-ant-oat01-x "
        model.confirm()
        #expect(setting.calls.last == "signIn token sk-ant-oat01-x")
        #expect(model.step == .signIn)
        // The pasted token stays while the server answers; the button waits.
        #expect(model.signInSecret == " sk-ant-oat01-x " && model.signingIn)
        #expect(model.actionTitle == "Signing in…" && !model.canConfirm)
        model.signInFailed("Invalid token")
        #expect(model.signInFailure == "Invalid token")
        #expect(!model.signingIn && model.canConfirm && model.signInSecret == " sk-ant-oat01-x ")
        model.syncConnections = false
        model.signedIn(ClaudeSignedIn(account: "me@example.com", method: .token))
        #expect(model.signInFailure == nil && model.signInSecret.isEmpty && !model.signingIn)
        #expect(setting.calls.last == "sync true false")
        #expect(model.step == .git)
        model.commitName = " Me "
        model.commitEmail = "me@example.com"
        model.confirm()
        #expect(setting.calls.contains("identity Me me@example.com"))
        model.close()
        #expect(setting.calls.last == "close")
    }

    @Test func aSignInFoundIsKeptOrChanged() {
        let model = model()
        model.signedIn = ClaudeSignedIn(account: "me@example.com", method: .account)
        model.confirm()
        model.confirm()
        #expect(!model.choosesSignIn)
        #expect(model.actionTitle == "Continue")
        model.changeSignIn()
        #expect(model.choosesSignIn)
        #expect(model.actionTitle == "Sign in")
        model.keepSignIn()
        model.confirm()
        #expect(model.step == .git)
    }

    @Test func stepsReachedOpenByAClickAndBackGoesBack() {
        let model = model()
        #expect(!model.canOpen(.install))
        model.signedIn = ClaudeSignedIn(account: "me", method: .account)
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
        #expect(model.step == .signIn)
    }

    @Test func gitAccessIsCheckedPerHostingAndCanWait() {
        let model = model()
        model.signedIn = ClaudeSignedIn(account: "me", method: .account)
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

    @Test("Continue on Git access checks the hostings not checked yet: a key added there ticks the step")
    func continueChecksTheHostings() {
        let model = model()
        model.signedIn = ClaudeSignedIn(account: "me", method: .account)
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
        model.signedIn = ClaudeSignedIn(account: "me", method: .account)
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
        #expect(SetupStep.listed.filter(model.isPassed) == [.requirements, .install, .signIn, .project])
        model.accessChecked("github.com", .keyAccepted)
        #expect(SetupStep.listed.filter(model.isPassed) == [.requirements, .install, .signIn, .git, .project])
        model.delegate = card
        model.confirm()
        #expect(setting.calls.last == "close")
        #expect(card.asked == ["setup closed"])
    }

    @Test func skippingTheProjectEndsTheSetup() {
        let model = model()
        model.signedIn = ClaudeSignedIn(account: "me", method: .account)
        for _ in 0..<4 { model.confirm() }
        model.skip()
        #expect(model.step == .done)
    }

    @Test func skippedOptionalStepsHaveNoTick() {
        let model = model()
        model.signedIn = ClaudeSignedIn(account: "me", method: .account)
        model.confirm()
        model.confirm()
        model.confirm()
        model.accessChecked("github.com", .denied("Permission denied (publickey)"))
        model.skip()
        model.skip()
        #expect(model.step == .done)
        #expect(SetupStep.listed.filter(model.isPassed) == [.requirements, .install, .signIn])
        #expect(!model.isDone(.git) && !model.isDone(.project))
        // A project the server had before the card opened counts.
        model.projectsThere = ["drakkar"]
        #expect(model.isPassed(.project) && !model.isSkipped(.project))
    }

    @Test func anotherProjectEndsTheSetupAndShowsWelcome() {
        let model = model()
        model.delegate = card
        model.signedIn = ClaudeSignedIn(account: "me", method: .account)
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
        for step in SetupStep.listed where step != .done {
            model.resume(at: step)
            #expect(model.hasCancelSetup, "\(step)")
        }
        model.cancelSetup()
        #expect(card.asked == ["setup cancelled"])
        model.resume(at: .done)
        #expect(!model.hasCancelSetup)
        #expect(setting.calls.isEmpty)
    }

    @Test func aSecretPastedForOneWayIsDroppedWhenTheWayChanges() {
        let model = model()
        model.method = .apiKey
        model.signInSecret = "sk-ant-api03-x"
        model.method = .account
        #expect(model.signInSecret.isEmpty)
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
        model.signedIn = ClaudeSignedIn(account: "me", method: .account)
        model.confirm()
        model.confirm()
        // At Claude sign-in: the steps passed open, the rest are greyed.
        #expect(model.step == .signIn)
        #expect(model.canOpen(.requirements) && model.canOpen(.install))
        for step in [SetupStep.git, .project, .done] {
            #expect(!model.canOpen(step) && model.isLocked(step), "\(step)")
        }
        model.open(.done)
        #expect(model.step == .signIn)
        model.confirm()
        // Signed in: any of them opens, The server is ready too.
        #expect(model.step == .git)
        #expect(model.canOpen(.project) && model.canOpen(.done))
        #expect(SetupStep.listed.allSatisfy { !model.isLocked($0) })
        model.open(.done)
        #expect(model.step == .done)
        #expect(model.actionTitle == "Done" && !model.hasBack && model.skipTitle == nil)
    }

    @Test func onlyWhatIsDoneIsTickedAndAnOptionalStepLeftUndoneIsSkipped() {
        let model = model()
        model.signedIn = ClaudeSignedIn(account: "me", method: .account)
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
        resumed.resume(at: .project)
        #expect(resumed.isSkipped(.git) && !resumed.isSkipped(.project))
        #expect(SetupStep.listed.filter(resumed.isPassed) == [.requirements, .install, .signIn])
    }

    @Test func aCardOfOneTaskHasNoStepsAndDoneOnlyCloses() {
        let model = model()
        model.delegate = card
        model.openCard(.gitAccess)
        #expect(model.task == .gitAccess)
        #expect(SetupStep.listed.allSatisfy { !model.canOpen($0) })
        #expect(KeyHint.line(model.taskHints) == "Esc close")
        model.finish()
        #expect(card.asked == ["setup closed"] && setting.calls == ["close"])
        #expect(SetupTask.gitAccess.title(on: "dev-1") == "Git access")
        #expect(SetupTask.gitAccess.subtitle(on: "dev-1") == "dev-1")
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

    @Test func theSignInCardShowsTheWaysSignsInAndStays() {
        let model = model()
        model.signedIn = ClaudeSignedIn(account: "me@example.com", method: .token)
        model.openCard(.signIn)
        #expect(model.choosesSignIn && model.method == .token)
        #expect(setting.calls.last == "prepare token")
        model.signInSecret = " sk-ant-oat01-y "
        model.confirm()
        #expect(setting.calls.last == "signIn token sk-ant-oat01-y")
        model.signedIn(ClaudeSignedIn(account: "me@example.com", method: .token))
        // No setup moves on, nothing synced: the card stays, saying so.
        #expect(model.task == .signIn && model.step == .requirements)
        #expect(model.signedInNow && model.choosesSignIn)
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
}
