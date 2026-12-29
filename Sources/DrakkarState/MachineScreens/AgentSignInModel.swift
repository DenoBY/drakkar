import DrakkarModel
import Foundation
import Observation

package struct AgentSignedIn: Hashable, Sendable {
    package var account: String
    package var method: AgentSignInMethod

    package init(account: String, method: AgentSignInMethod) {
        self.account = account
        self.method = method
    }
}

/// A code the user enters in a browser to sign an agent in on a server.
package struct AgentSignInCode: Hashable, Sendable {
    package var code: String
    package var page: String
    package var expiresAt: Date

    package init(_ code: String, page: String, expiresAt: Date) {
        self.code = code
        self.page = page
        self.expiresAt = expiresAt
    }

    /// The page without its scheme: `auth.openai.com/codex/device`.
    package var shownPage: String { page.replacing(/^https:\/\//, with: "") }

    package func expiry(now: Date) -> String {
        let minutes = Int((expiresAt.timeIntervalSince(now) / 60).rounded(.down))
        return minutes > 0 ? "It expires in \(minutes) min." : "It expires in less than a minute."
    }
}

/// Why a sign-in on a server did not take.
package enum AgentSignInFailure: Hashable, Sendable {
    case words(String)
    /// The agent's maker refused the server itself, in a title such as `OpenAI refused this server (403)`: only a proxy
    /// helps.
    case refusedServer(String)
}

/// How one agent signs in on a server: the ways, the page or the code of the account, the secret pasted, and what came
/// of the last try.
///
/// A step of the setup and a card of its own show it.
@Observable
@MainActor
package final class AgentSignInModel {
    package let agent: AgentKind
    package let ways: [AgentSignInWay]

    /// The sign-in found on the server, `nil` while there is none.
    package var signedIn: AgentSignedIn?
    /// Whether the sign-in shown took in this card, which says `signed in just now`.
    package private(set) var signedInNow = false
    /// The user asked to sign in another way though a sign-in is there.
    package private(set) var isChanging = false
    /// Whether the ways to sign in stay on after one took, as in the card that only signs in.
    @ObservationIgnored package var keepsChoosing = false
    /// Whether it is on the screen: only then a sign-in with an account waits on the server.
    package private(set) var isShown = false
    package var method: AgentSignInMethod {
        didSet {
            guard method != oldValue else { return }
            isSigningIn = false
            secret = ""
            failure = nil
            prepare()
        }
    }
    /// The page that shows the code to paste, for an account that signs in so.
    package var page: String?
    /// The code to enter, for an account that signs in so.
    package var code: AgentSignInCode?
    package var secret = "" {
        didSet { if secret.isEmpty, !oldValue.isEmpty { secretFieldID += 1 } }
    }
    /// Changes as the pasted secret is taken away, so the field is made anew: an emptied field keeps the scroll of
    /// a long code, and its prompt shows cut, `i shows`.
    package private(set) var secretFieldID = 0
    /// Why the last sign-in did not take; `nil` once one is under way.
    package private(set) var failure: AgentSignInFailure?
    /// A pasted secret is on its way: it stays in its field, which waits with its button for the answer.
    package private(set) var isSigningIn = false
    package var syncsInstructions = true

    @ObservationIgnored private weak var setting: (any MachineSetting)?

    package init(_ agent: AgentKind, setting: (any MachineSetting)?) {
        self.agent = agent
        self.setting = setting
        ways = agent.serverSetup?.signInWays ?? []
        method = ways.first?.method ?? .account
    }

    package var way: AgentSignInWay? { ways.first { $0.method == method } }

    package var maker: String { agent.definition?.maker ?? agent.displayName }

    package var isRefused: Bool {
        if case .refusedServer = failure { true } else { false }
    }

    /// What of this Mac goes with the instructions, and what does not.
    package var instructionsNote: String {
        guard let definition = agent.definition else { return "Instructions from this Mac." }
        let folders = definition.instructionFolders.joined(separator: " and ")
        let files = "\(definition.instructionFiles) from this Mac's \(folders)."
        guard let settings = definition.profile.program?.settingsFile.split(separator: "/").last else { return files }
        return "\(files) Sign-in, history and \(settings) stay separate."
    }

    /// Whether the ways to sign in show rather than the sign-in found.
    package var choosesWay: Bool { signedIn == nil || isChanging || keepsChoosing }

    var isBeingSignedInByUser: Bool { way?.paste == nil ? code != nil : isSigningIn }

    private var trimmedSecret: String { secret.trimmingCharacters(in: .whitespaces) }

    /// Whether the button signs in: a secret is pasted, or a sign-in that shows a code failed and can be tried again.
    package var canSignIn: Bool {
        guard choosesWay, !isSigningIn else { return false }
        return way?.paste == nil ? failure != nil : !trimmedSecret.isEmpty
    }

    /// The button that signs in: a sign-in that shows a code needs none until it failed.
    package var actionTitle: String? {
        if way?.paste == nil { return failure == nil ? nil : "Try again" }
        return isSigningIn ? "Signing in…" : "Sign in"
    }

    // MARK: - What the user does

    package func shown() {
        isShown = true
        prepare()
    }

    package func hidden() {
        isShown = false
        isSigningIn = false
        setting?.prepareSignIn(of: agent, nil)
    }

    /// Change: the ways to sign in, the sign-in found kept until another one works.
    package func change() {
        isChanging = true
        failure = nil
        method = signedIn?.method ?? method
        prepare()
    }

    /// Keep this sign-in.
    package func keep() {
        isChanging = false
        isSigningIn = false
        secret = ""
        failure = nil
        setting?.prepareSignIn(of: agent, nil)
    }

    /// Sign in with what is pasted, or Try again of a sign-in that shows a code.
    package func signIn() {
        guard canSignIn, let setting else { return }
        failure = nil
        guard way?.paste != nil else {
            code = nil
            setting.prepareSignIn(of: agent, method)
            return
        }
        // The secret stays in its field until the server answers: signed in clears it, a failure leaves it to fix.
        isSigningIn = true
        setting.signIn(agent, method, secret: trimmedSecret)
    }

    private func prepare() {
        guard isShown, choosesWay else { return }
        setting?.prepareSignIn(of: agent, method)
    }

    // MARK: - What the server tells

    package func took(_ signIn: AgentSignedIn) {
        signedIn = signIn
        isChanging = false
        isSigningIn = false
        signedInNow = true
        failure = nil
        page = nil
        code = nil
        secret = ""
    }

    package func failed(_ failure: AgentSignInFailure) {
        isSigningIn = false
        code = nil
        self.failure = failure
    }
}
