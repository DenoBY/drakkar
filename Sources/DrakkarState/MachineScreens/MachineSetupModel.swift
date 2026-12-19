import DrakkarCore
import Foundation
import Observation

/// A step of setting a server up, in order; The server is ready is the last.
package enum SetupStep: Int, CaseIterable, Comparable, Sendable {
    case requirements, install, signIn, git, project, done

    /// The steps listed on the left, the last among them.
    package static let listed: [SetupStep] = allCases

    package var title: String {
        switch self {
        case .requirements: "Requirements"
        case .install: "Install"
        case .signIn: "Claude sign-in"
        case .git: "Git access"
        case .project: "First project"
        case .done: "The server is ready"
        }
    }

    /// Whether the server works without it: the setup counts as finished after Claude sign-in, these may stay undone.
    package var isOptional: Bool { self == .git || self == .project }

    /// The step's name as the machine list keeps it: `requirements`, `signIn`.
    package var key: String {
        switch self {
        case .requirements: "requirements"
        case .install: "install"
        case .signIn: "signIn"
        case .git: "git"
        case .project: "project"
        case .done: "done"
        }
    }

    /// The step named `key`; `nil` for a name no step has.
    package init?(key: String) {
        guard let step = Self.allCases.first(where: { $0.key == key }) else { return nil }
        self = step
    }

    package static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// One thing to change on a server set up before, as a link of its page opens it: a card of its own, without the
/// steps of the setup.
package enum SetupTask: Hashable, Sendable {
    /// Show key and Set up git access…: the server's key and the hostings of the user's projects.
    case gitAccess
    /// Change…, Replace token… and Sign in again… of the Claude sign-in.
    case signIn
    /// Change… of Commits as: the name and email of the server's commits.
    case commits
    /// Add a project…: the projects of Welcome with an origin.
    case addProject
    /// Fix on server… of a requirement the server lacks.
    case fix(ServerRequirement.Kind)

    /// The card's title, with the server's name in it where the title is an action: `Add a project to dev-1`.
    package func title(on machine: String) -> String {
        switch self {
        case .gitAccess: "Git access"
        case .signIn: "Claude sign-in"
        case .commits: "Commits as"
        case .addProject: "Add a project to \(machine)"
        case .fix: "Fix on \(machine)"
        }
    }

    /// The server's name after the title, grey, where the title does not name it.
    package func subtitle(on machine: String) -> String? {
        switch self {
        case .gitAccess, .signIn, .commits: machine
        case .addProject, .fix: nil
        }
    }
}

/// One line of what the server has and lacks, from the first look at it.
package struct ServerRequirement: Identifiable, Hashable, Sendable {
    /// What the line is about; a missing piece is one of the server check's problems.
    package enum Kind: String, Hashable, Sendable {
        case system, disk, memory, tools, home, hostFolder, installTools, ssh, git, linger, sandbox
    }

    /// Whether the server has what the line is about.
    package enum Verdict: Hashable, Sendable {
        case met
        /// Agents work without it, with less.
        case warning
        /// The host cannot be installed until it is fixed.
        case blocking
    }

    /// Where fixing it with the command is.
    package enum Fix: Hashable, Sendable {
        case none
        /// Asking the sudo password once.
        case password
        case running
        case fixed
        /// The command failed; what it printed.
        case failed(String)
    }

    package var kind: Kind
    package var verdict: Verdict
    /// Such as `Linger is off`.
    package var title: String
    /// On the right, such as `Ubuntu 24.04` or `agents stop when you log out`.
    package var detail: String
    /// Why it matters, under the list: a bold lead and its text.
    package var why: (lead: String, text: String)?
    /// The command that fixes it, with sudo when it needs it.
    package var command: String?
    /// The title once fixed, such as `Linger is on`.
    package var fixedTitle: String?
    package var fix: Fix = .none

    package var id: Kind { kind }

    package init(
        _ kind: Kind,
        _ verdict: Verdict,
        title: String,
        detail: String = "",
        why: (lead: String, text: String)? = nil,
        command: String? = nil,
        fixedTitle: String? = nil
    ) {
        self.kind = kind
        self.verdict = verdict
        self.title = title
        self.detail = detail
        self.why = why
        self.command = command
        self.fixedTitle = fixedTitle
    }

    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.kind == rhs.kind && lhs.verdict == rhs.verdict && lhs.title == rhs.title && lhs.detail == rhs.detail
            && lhs.why?.lead == rhs.why?.lead && lhs.why?.text == rhs.why?.text && lhs.command == rhs.command
            && lhs.fixedTitle == rhs.fixedTitle && lhs.fix == rhs.fix
    }

    package func hash(into hasher: inout Hasher) {
        hasher.combine(kind)
        hasher.combine(title)
        hasher.combine(fix)
    }
}

/// A line of the install: done, running with its share, or waiting.
package struct InstallItem: Identifiable, Hashable, Sendable {
    /// Where the line of the install is.
    package enum Progress: Hashable, Sendable {
        case waiting
        case running(Double)
        case done
        case failed(String)
        /// Stopped for a while, such as a dropped connection; the detail says why.
        case interrupted(String)
        /// Waits for the user's answer elsewhere, such as "Run this setup?" in the window.
        case asking
    }

    package var title: String
    /// On the right: a size and digest once done, such as `4.1 MB · sha256 ok`.
    package var detail: String
    package var progress: Progress

    package var id: String { title }

    package init(_ title: String, detail: String = "", progress: Progress = .waiting) {
        self.title = title
        self.detail = detail
        self.progress = progress
    }
}

/// How Claude agents on the server sign in.
package enum ClaudeSignInMethod: String, CaseIterable, Hashable, Sendable {
    case account, token, apiKey

    package var title: String {
        switch self {
        case .account: "Claude account"
        case .token: "Token from this Mac"
        case .apiKey: "API key"
        }
    }

    package var note: String {
        switch self {
        case .account:
            "Sign in to claude.ai on this Mac, paste the code. Everything works, Remote Control and connectors "
                + "too. Claude Code keeps the sign-in fresh by itself."
        case .token:
            "claude setup-token: a year without signing in; Drakkar warns before it ends. Model requests only — "
                + "no Remote Control, no claude.ai connectors."
        case .apiKey: "Billed per use in the Console, even if you have a subscription."
        }
    }
}

/// The Claude sign-in found on the server.
package struct ClaudeSignedIn: Hashable, Sendable {
    package var account: String
    package var method: ClaudeSignInMethod

    package init(account: String, method: ClaudeSignInMethod) {
        self.account = account
        self.method = method
    }
}

/// A git hosting, a common one or one of the projects' origins, and whether the server reaches it.
package struct GitHosting: Identifiable, Hashable, Sendable {
    /// What the server's git can do with the hosting.
    package enum Access: Hashable, Sendable {
        case unchecked
        case checking
        /// `git ls-remote` of a project's origin there answered.
        case fetchAndPush
        /// The hosting's ssh greeted the account of the server's key: it holds none of the projects to ask.
        case keyAccepted
        /// What git or ssh said.
        case denied(String)

        /// Whether the server's key works there.
        package var isReached: Bool { self == .fetchAndPush || self == .keyAccepted }
    }

    /// `github.com`, or `git.home.lan:2222` for one of the user's own.
    package var host: String
    /// Where the server's key is added, `nil` for a hosting of the user's own.
    package var keysPage: String?
    /// The names of the user's projects whose origin is there.
    package var projects: [String]
    package var access: Access

    package var id: String { host }

    package init(host: String, keysPage: String? = nil, projects: [String] = [], access: Access = .unchecked) {
        self.host = host
        self.keysPage = keysPage
        self.projects = projects
        self.access = access
    }
}

/// A project the setup offers to put on the server first.
package struct SetupProjectChoice: Identifiable, Hashable, Sendable {
    package var name: String
    /// Its origin, such as `github.com:DenoBY/drakkar`.
    package var origin: String
    /// What putting it there does, in a line.
    package var note: String

    package var id: String { name }

    package init(name: String, origin: String, note: String) {
        self.name = name
        self.origin = origin
        self.note = note
    }
}

/// What the setup card asks of whoever shows it.
@MainActor
package protocol MachineSetupDelegate: AnyObject {
    /// Close and Esc: the card goes; the machine stays in Settings › Machines.
    func setupClosed(_ setup: MachineSetupModel)
    /// Cancel setup: the server leaves the list as if never added, and what the setup put on it goes.
    func setupCancelled(_ setup: MachineSetupModel)
    /// Open in a tab of the setup-token: a shell tab on this Mac with `command` typed at its prompt.
    func setup(_ setup: MachineSetupModel, opensInTab command: String)
    /// Another project or folder…: the setup ended, and Welcome, whose projects' menus add them, comes forward.
    func setupPicksAnotherProject(_ setup: MachineSetupModel)
}

/// What sets a server up for the setup card.
///
/// It reports back through the events of ``MachineSetupModel``, such as ``MachineSetupModel/fixed(_:failure:)``.
@MainActor
package protocol MachineSetting: AnyObject {
    /// Runs the command that fixes `requirement` with sudo, its password asked once.
    func fix(_ requirement: ServerRequirement.Kind, sudoPassword: String)
    /// Whether it can tell sudo asks no password, for ``fixWithoutPassword(_:)``.
    var looksAtSudo: Bool { get }
    /// Runs the fix of `requirement` at once when sudo asks no password there (root, or `NOPASSWD`); false, and
    /// nothing run, when it does.
    func fixWithoutPassword(_ requirement: ServerRequirement.Kind) async -> Bool
    /// Looks at the server again.
    func checkAgain()
    /// Uploads and starts the host, installs Claude Code.
    func install()
    /// The way to sign in shown changed: the account's page is asked for ahead; `nil` while no way is shown.
    func prepareSignIn(_ method: ClaudeSignInMethod?)
    /// Signs Claude in on the server the way chosen, with the code, token or key pasted.
    func signIn(_ method: ClaudeSignInMethod, secret: String)
    /// The sign-in step is left forward: what the user chose to sync to the server.
    func keepSync(instructions: Bool, connections: Bool)
    /// Asks the hosting from the server with git, as Check access does.
    func checkAccess(_ hosting: String)
    /// Gives the server's git the commits' name and email where it has none.
    func setIdentity(name: String, email: String)
    /// Puts the project on the server: the sheet of how it gets there follows.
    func addProject(_ name: String)
    /// The card closes: what waits for the user, such as a sign-in, stops; an install goes on.
    func close()
}

extension MachineSetting {
    package var looksAtSudo: Bool { false }

    package func fixWithoutPassword(_ requirement: ServerRequirement.Kind) async -> Bool { false }
}

/// The setup of a server after Connect a server: requirements, install, Claude sign-in, git access, the first
/// project.
@Observable
@MainActor
package final class MachineSetupModel {
    /// The server's name, such as `dev-4`.
    package let machine: String
    /// `deploy@dev-4.example.net · Ubuntu 24.04 · x86_64`.
    package let subtitle: String
    package private(set) var step: SetupStep = .requirements
    /// The furthest step reached: a click goes back to any step up to it.
    package private(set) var reached: SetupStep = .requirements
    /// The optional steps left undone: their circle stays empty, `skipped` in place of `optional`.
    private var leftUndone: Set<SetupStep> = []
    /// The one thing the card changes, opened from a link of the server's page; `nil` for the setup with its steps.
    package private(set) var task: SetupTask?

    package var requirements: [ServerRequirement]
    /// The requirement whose fix asks for the sudo password.
    package var sudoPassword = ""
    package var installItems: [InstallItem] = []
    /// The last install of Claude Code failed to download it: its line offers to change the proxy it went through.
    package var claudeDownloadFailed = false
    /// The server's proxy: Use This Mac's proxy on Requirements, Change… of a failed download; `nil` without the
    /// proxy's settings.
    package var proxy: SetupProxy?
    /// Where everything goes on the server.
    package var hostFolder = "~/.drakkar-host"

    /// The sign-in found on the server, `nil` while there is none.
    package var signedIn: ClaudeSignedIn?
    /// Whether the sign-in shown took in this card: Claude sign-in says `signed in just now`.
    package private(set) var signedInNow = false
    /// The user asked to sign in another way though a sign-in is there.
    package private(set) var changingSignIn = false
    package var method: ClaudeSignInMethod = .account {
        didSet {
            guard method != oldValue else { return }
            signingIn = false
            signInSecret = ""
            if choosesSignIn { setting?.prepareSignIn(method) }
        }
    }
    /// The page claude.ai signs in on, for the account.
    package var signInURL: String?
    /// The code claude.ai shows, the token or the key pasted.
    package var signInSecret = "" {
        didSet { if signInSecret.isEmpty, !oldValue.isEmpty { secretFieldID += 1 } }
    }
    /// Changes as the pasted secret is taken away, so the field is made anew: an emptied field keeps the scroll of
    /// a long code, and its prompt shows cut, `i shows`.
    package private(set) var secretFieldID = 0
    /// Why the last sign-in did not take, in the words of the server's Claude Code; `nil` once one is under way.
    package private(set) var signInFailure: String?
    /// A sign-in is under way: the pasted secret stays in its field, which waits with its button for the answer.
    package private(set) var signingIn = false
    package var syncInstructions = true
    package var syncConnections = true

    /// The server's key for git hostings.
    package var serverKey = ""
    package var hostings: [GitHosting] = []
    package var commitName = ""
    package var commitEmail = ""

    package var projects: [SetupProjectChoice] = []
    package var pickedProject: String?
    /// The id of Another project or folder… among the choices of First project.
    package static let anotherProject = "\u{0}another"
    /// The project put on the server, for the summary.
    package private(set) var placedProject: (name: String, path: String)?
    /// The names of the projects the server had before the card opened: First project counts as done with one, and
    /// Add a project to greys them.
    package var projectsThere: Set<String> = []
    /// Whether the server had a project before the card opened.
    package var hadProject: Bool { !projectsThere.isEmpty }

    /// Whoever shows the card: Close, Cancel setup, Open in a tab, Another project or folder….
    @ObservationIgnored package weak var delegate: (any MachineSetupDelegate)?
    /// Whether the footer offers Cancel setup: the server's setup is not finished.
    ///
    /// A server set up before opens the card to fix one step, and leaves the list only by Remove machine.
    package var offersCancel = false
    /// Held by whoever shows the card, so a closed card does not keep the setup.
    @ObservationIgnored private weak var setting: (any MachineSetting)?

    package init(
        machine: String,
        subtitle: String,
        requirements: [ServerRequirement],
        setting: any MachineSetting
    ) {
        self.machine = machine
        self.subtitle = subtitle
        self.requirements = requirements
        self.setting = setting
    }

    // MARK: - Steps

    /// Whether a click on `step` in the list opens it: a step reached; Git access, First project and The server is
    /// ready too once Requirements, Install and Claude sign-in are done.
    package func canOpen(_ step: SetupStep) -> Bool {
        guard task == nil, step != self.step else { return false }
        return step <= reached || ((step.isOptional || step == .done) && requiredDone)
    }

    /// Whether Requirements, Install and Claude sign-in are behind: the server works.
    private var requiredDone: Bool { reached > .signIn }

    /// Opens a step of the list.
    package func open(_ step: SetupStep) {
        guard canOpen(step) else { return }
        advance(to: step)
    }

    /// Opens the setup at `step`, as Continue setup… does: the steps before it count as passed, the optional ones
    /// among them not done as skipped.
    package func resume(at step: SetupStep) {
        leftUndone.formUnion(SetupStep.listed.filter { $0 < step && $0.isOptional })
        advance(to: step)
    }

    /// Opens the card of `task` alone, as a link of the server's page does: Claude sign-in shows the ways to sign in,
    /// Fix on runs the fix, or asks the sudo password for it.
    package func openCard(_ task: SetupTask) {
        self.task = task
        switch task {
        case .signIn: changeSignIn()
        case .fix(let kind): if unmet.contains(where: { $0.kind == kind }) { askToFix(kind) }
        case .gitAccess, .commits, .addProject: break
        }
    }

    /// Whether the step's tick shows in the list: a required step passed; an optional one only once done, not when it
    /// was skipped; never The server is ready.
    package func isPassed(_ step: SetupStep) -> Bool {
        switch step {
        case .git, .project: isDone(step)
        case .done: false
        default: step < reached
        }
    }

    /// Whether an optional step was left undone: its circle stays empty and it says `skipped`.
    package func isSkipped(_ step: SetupStep) -> Bool {
        // Git access whose checks still run is not skipped yet: an answer may tick it.
        let checking = step == .git && hostings.contains { $0.access == .checking }
        return step.isOptional && leftUndone.contains(step) && !isDone(step) && !checking
    }

    /// Whether a step is out of reach yet: greyed in the list, with no hover.
    package func isLocked(_ step: SetupStep) -> Bool {
        step != self.step && !canOpen(step) && step > reached
    }

    /// Whether an optional step did its job: Git access once a hosting takes the server's key, First project once the
    /// server has a project.
    package func isDone(_ step: SetupStep) -> Bool {
        switch step {
        case .git: hostings.contains { $0.access.isReached }
        case .project: placedProject != nil || hadProject
        default: step < reached
        }
    }

    /// Shows `next`: an optional step left undone counts as skipped, and so do all of them once the last step shows.
    private func advance(to next: SetupStep) {
        if step.isOptional, next != step, !isDone(step) { leftUndone.insert(step) }
        step = next
        if next > reached { reached = next }
        if next == .done { leftUndone.formUnion(SetupStep.listed.filter(\.isOptional)) }
    }

    /// Whether a requirement still keeps the host from installing.
    package var isBlocked: Bool {
        requirements.contains { $0.verdict == .blocking && $0.fix != .fixed }
    }

    /// Whether the install finished.
    package var isInstalled: Bool {
        !installItems.isEmpty && installItems.allSatisfy { $0.progress == .done }
    }

    /// Whether the sign-in step shows the ways to sign in rather than the sign-in found; the card of Claude sign-in
    /// always does.
    package var choosesSignIn: Bool { signedIn == nil || changingSignIn || task == .signIn }

    // MARK: - Footer

    /// The default action's title of the step shown.
    package var actionTitle: String {
        switch step {
        case .requirements: "Install"
        case .install, .git: "Continue"
        case .signIn: choosesSignIn ? (signingIn ? "Signing in…" : "Sign in") : "Continue"
        case .project: pickedProject == Self.anotherProject ? "Continue" : "Add \(pickedProject ?? "project")…"
        case .done: "Done"
        }
    }

    package var canConfirm: Bool {
        switch step {
        // A fix still running on the server, such as apt-get, would race the install.
        case .requirements: !isBlocked && !requirements.contains { $0.fix == .running }
        case .install: isInstalled
        case .signIn: !choosesSignIn || (!signingIn && !signInSecret.trimmingCharacters(in: .whitespaces).isEmpty)
        case .git, .done: true
        case .project: pickedProject != nil
        }
    }

    /// Skip of the optional steps.
    package var skipTitle: String? { step.isOptional ? "Skip" : nil }

    /// Back on the steps after the install; the install itself runs on.
    package var hasBack: Bool { step == .signIn || step.isOptional }

    /// Whether the footer shows Cancel setup: on every step but Done.
    package var hasCancelSetup: Bool { offersCancel && step != .done }

    package var hints: [KeyHint] {
        let close = KeyHint("Esc", "close")
        switch step {
        case .requirements: return [KeyHint("↵", "install"), close]
        case .install: return [close]
        case .signIn: return [KeyHint("↵", choosesSignIn ? "sign in" : "continue"), close]
        case .git, .project: return [KeyHint("↵", "continue"), close]
        case .done: return [KeyHint("↵", "done"), close]
        }
    }

    /// ↵ and the default button; in a card of one task, Sign in of Claude sign-in, else Done.
    package func confirm() {
        if let task {
            if task == .signIn { signInNow() } else { finish() }
            return
        }
        guard canConfirm, let setting else { return }
        switch step {
        case .requirements:
            startInstall(setting)
        case .install:
            advance(to: .signIn)
        case .signIn:
            if choosesSignIn { signInNow() } else { leaveSignIn() }
        case .git:
            leaveGit(setting)
        case .project:
            confirmProject(setting)
        case .done:
            close()
        }
    }

    /// Install of Requirements: the install starts, unless it ran.
    private func startInstall(_ setting: any MachineSetting) {
        advance(to: .install)
        if installItems.isEmpty || !isInstalled { setting.install() }
    }

    /// Add <project>… on First project; Another project or folder… ends the setup and shows Welcome.
    private func confirmProject(_ setting: any MachineSetting) {
        guard let pickedProject else { return }
        guard pickedProject != Self.anotherProject else {
            advance(to: .done)
            delegate?.setupPicksAnotherProject(self)
            return
        }
        setting.addProject(pickedProject)
    }

    /// Continue on Git access: the commits' name and email go to the server, when both are there, and each hosting not
    /// checked yet is, so a key added there without Check access ticks the step rather than leaving it skipped.
    private func leaveGit(_ setting: any MachineSetting) {
        let name = commitName.trimmingCharacters(in: .whitespaces)
        let email = commitEmail.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty, !email.isEmpty { setting.setIdentity(name: name, email: email) }
        for hosting in hostings where hosting.access == .unchecked { checkAccess(hosting.host) }
        advance(to: .project)
    }

    /// Back: the step before.
    package func back() {
        guard hasBack, let previous = SetupStep(rawValue: step.rawValue - 1) else { return }
        advance(to: previous)
    }

    /// Set up later and Skip: the step is left for later.
    package func skip() {
        switch step {
        case .git: advance(to: .project)
        case .project: advance(to: .done)
        default: break
        }
    }

    // MARK: - Requirements

    /// Fix on server…: runs the command of `kind` at once where sudo asks no password, such as for root; else asks
    /// the password.
    package func askToFix(_ kind: ServerRequirement.Kind) {
        // One password field at a time: another prompt still open closes.
        for index in requirements.indices where requirements[index].fix == .password {
            requirements[index].fix = .none
        }
        sudoPassword = ""
        guard let setting, setting.looksAtSudo else {
            update(kind) { $0.fix = .password }
            return
        }
        update(kind) { $0.fix = .running }
        Task { [weak self] in
            guard await !setting.fixWithoutPassword(kind) else { return }
            self?.update(kind) { $0.fix = .password }
        }
    }

    /// Runs the fix of `kind` with the password typed.
    package func runFix(_ kind: ServerRequirement.Kind) {
        guard !sudoPassword.isEmpty, let setting else { return }
        let password = sudoPassword
        sudoPassword = ""
        update(kind) { $0.fix = .running }
        setting.fix(kind, sudoPassword: password)
    }

    /// Cancel of the password asked.
    package func cancelFix(_ kind: ServerRequirement.Kind) {
        sudoPassword = ""
        update(kind) { $0.fix = .none }
    }

    /// Check again: the server is looked at anew.
    package func checkAgain() {
        setting?.checkAgain()
    }

    /// The fix of `kind` ran: what it printed when it failed.
    package func fixed(_ kind: ServerRequirement.Kind, failure: String? = nil) {
        update(kind) { requirement in
            if let failure {
                requirement.fix = .failed(failure)
            } else {
                requirement.fix = .fixed
                requirement.verdict = .met
                if let fixedTitle = requirement.fixedTitle { requirement.title = fixedTitle }
                requirement.detail = "fixed just now"
            }
        }
    }

    private func update(_ kind: ServerRequirement.Kind, _ change: (inout ServerRequirement) -> Void) {
        guard let index = requirements.firstIndex(where: { $0.kind == kind }) else { return }
        change(&requirements[index])
    }

    /// The requirements that are not met, under the list, each with its command.
    package var unmet: [ServerRequirement] {
        requirements.filter { $0.command != nil && ($0.verdict != .met || $0.fix == .fixed) }
    }

    // MARK: - Sign-in

    /// Change: the ways to sign in, the sign-in found kept until another one works.
    package func changeSignIn() {
        changingSignIn = true
        method = signedIn?.method ?? .account
        setting?.prepareSignIn(method)
    }

    /// Keep this sign-in.
    package func keepSignIn() {
        changingSignIn = false
        signingIn = false
        signInSecret = ""
        signInFailure = nil
        setting?.prepareSignIn(nil)
    }

    /// The server signed in: the sign-in step can move on; the card of Claude sign-in stays, saying so.
    package func signedIn(_ signIn: ClaudeSignedIn) {
        signedIn = signIn
        changingSignIn = false
        signingIn = false
        signInFailure = nil
        signInURL = nil
        signInSecret = ""
        guard task == nil else {
            signedInNow = true
            return
        }
        if step == .signIn { leaveSignIn() }
    }

    /// The sign-in did not take: why, in the words of the server's Claude Code.
    package func signInFailed(_ reason: String) {
        signingIn = false
        signInFailure = reason
    }

    private func leaveSignIn() {
        setting?.keepSync(instructions: syncInstructions, connections: syncConnections)
        advance(to: .git)
    }

    // MARK: - Git

    /// Check access of `host`: git asks the hosting from the server.
    package func checkAccess(_ host: String) {
        guard let index = hostings.firstIndex(where: { $0.host == host }) else { return }
        hostings[index].access = .checking
        setting?.checkAccess(host)
    }

    /// What the check of `host` found.
    package func accessChecked(_ host: String, _ access: GitHosting.Access) {
        guard let index = hostings.firstIndex(where: { $0.host == host }) else { return }
        hostings[index].access = access
    }

    // MARK: - A card of one task

    /// Sign in of the card of Claude sign-in, by its button or ↵ in its field.
    package func signInNow() {
        let secret = signInSecret.trimmingCharacters(in: .whitespaces)
        guard !secret.isEmpty, !signingIn, let setting else { return }
        signInFailure = nil
        // The secret stays in its field until the server answers: signed in clears it, a failure leaves it to fix.
        signingIn = true
        setting.signIn(method, secret: secret)
    }

    /// Whether Done of the card can be clicked: Commits as wants both a name and an email.
    package var canFinish: Bool {
        guard task == .commits else { return true }
        return !commitName.trimmingCharacters(in: .whitespaces).isEmpty
            && !commitEmail.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// The key hints of the card: Commits as is a form that Done saves and Esc cancels; the rest act at once and Done
    /// only closes.
    package var taskHints: [KeyHint] {
        task == .commits ? [KeyHint("↵", "done"), KeyHint("Esc", "cancel")] : [KeyHint("Esc", "close")]
    }

    /// Done of the card: Commits as gives the server's git the name and email typed; the card closes.
    package func finish() {
        guard canFinish else { return }
        if task == .commits {
            setting?.setIdentity(
                name: commitName.trimmingCharacters(in: .whitespaces),
                email: commitEmail.trimmingCharacters(in: .whitespaces)
            )
        }
        close()
    }

    /// Add… of a project in Add a project to: the sheet of how it gets to the server follows.
    package func add(_ project: String) {
        setting?.addProject(project)
    }

    // MARK: - Project and done

    /// The project went onto the server: the setup is done.
    package func placed(_ name: String, path: String) {
        placedProject = (name, path)
        advance(to: .done)
    }

    /// Cancel setup: the card closes, and the server goes with what the setup put on it.
    package func cancelSetup() {
        guard hasCancelSetup else { return }
        delegate?.setupCancelled(self)
    }

    /// Esc and Close: the card closes; an install still running finishes in the background.
    package func close() {
        setting?.close()
        delegate?.setupClosed(self)
    }

    /// Open in a tab of the setup-token: a shell tab on this Mac with `command` typed at its prompt.
    package func openInTab(_ command: String) {
        delegate?.setup(self, opensInTab: command)
    }
}
