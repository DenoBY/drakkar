import DrakkarModel
import DrakkarServices
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

@MainActor
@Suite("Which agents are installed, and which is the main one until the user picks")
struct AgentProgramsTests {
    private final class Program: AgentLocator, Sendable {
        let lookupDescription = "on PATH"
        let isThere: Mutex<Bool>

        init(_ isThere: Bool) { self.isThere = Mutex(isThere) }

        func locate(configuredPath: String?) async -> AgentLocation {
            isThere.withLock { $0 } ? .found(URL(filePath: "/bin/agent")) : .notFound(configuredPath: configuredPath)
        }

        func forget() async {}

        static let version = "9.9.9"
        func version(of program: URL) async -> String? { Self.version }
    }

    private struct NoFiles: Error {}

    private let harness = Harness()
    private let claude = Program(true)
    private let codex = Program(true)
    private let programs: AgentPrograms

    init() {
        programs = AgentPrograms(
            adapters: AgentAdapterSet([
                ClaudeAdapter(locator: claude, writeHookFiles: { _, _ in throw NoFiles() }),
                CodexAdapter(
                    locator: codex,
                    writeFiles: { _, _ in throw NoFiles() },
                    writeAutomationFiles: { _ throws(AgentHeadlessRefusal) in
                        throw AgentHeadlessRefusal(cause: .programNotFound, description: "none")
                    }
                ),
            ]),
            appSettings: harness.store.appSettings
        )
    }

    private var chosen: AgentKind? { harness.store.settings.chosenMainAgent }
    private let earlier = Date(timeIntervalSince1970: 1_000)
    private let later = Date(timeIntervalSince1970: 2_000)

    @Test("The one installed is the main one; of two, the one with the fresher session; without sessions, Claude")
    func choice() {
        let both: [AgentKind] = [.claude, .codex]
        #expect(AgentPrograms.mainAgent(of: [.codex], lastActivity: [.claude: later]) == .codex)
        #expect(AgentPrograms.mainAgent(of: both, lastActivity: [.claude: earlier, .codex: later]) == .codex)
        #expect(AgentPrograms.mainAgent(of: both, lastActivity: [.claude: later, .codex: earlier]) == .claude)
        #expect(AgentPrograms.mainAgent(of: both, lastActivity: [.codex: earlier]) == .codex)
        #expect(AgentPrograms.mainAgent(of: both, lastActivity: [:]) == .claude)
        #expect(AgentPrograms.mainAgent(of: [], lastActivity: [.claude: later]) == nil)
    }

    @Test("The choice is saved once: later work in the other agent does not change it")
    func savedOnce() async {
        await programs.refresh(.start)
        await programs.settleMainAgent(lastActivity: [.claude: earlier, .codex: later])
        #expect(chosen == .codex)
        #expect(programs.installed == [.codex, .claude])
        await programs.settleMainAgent(lastActivity: [.claude: later, .codex: earlier])
        #expect(chosen == .codex)
    }

    @Test("With nothing installed nothing is saved; the first one installed later is taken")
    func noneInstalled() async {
        claude.isThere.withLock { $0 = false }
        codex.isThere.withLock { $0 = false }
        await programs.refresh(.start)
        await programs.settleMainAgent(lastActivity: [.claude: later])
        #expect(chosen == nil)
        #expect(programs.installed.isEmpty)
        codex.isThere.withLock { $0 = true }
        await programs.refreshMissing()
        await programs.settleMainAgent(lastActivity: [.claude: later])
        #expect(chosen == .codex)
        #expect(programs.installed == [.codex])
    }

    @Test("Who had Drakkar before the choice keeps Claude, even while it is not found")
    func upgraded() async {
        claude.isThere.withLock { $0 = false }
        await programs.refresh(.start)
        await programs.keepDefaultMainAgent()
        #expect(chosen == .claude)
        await programs.settleMainAgent(lastActivity: [.codex: later])
        #expect(chosen == .claude)
    }

    @Test("A look at the start keeps the version a full one told of the same program")
    func keepsVersion() async {
        await programs.check(.claude, .full)
        #expect(programs.checks[.claude]?.found?.version == Program.version)
        await programs.check(.claude, .start)
        #expect(programs.checks[.claude]?.found?.version == Program.version)
        claude.isThere.withLock { $0 = false }
        await programs.check(.claude, .start)
        #expect(!programs.isInstalled(.claude))
    }
}
