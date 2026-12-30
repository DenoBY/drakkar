#if canImport(DrakkarHostDarwin)
    import DrakkarHost
    import DrakkarHostDarwin
    import DrakkarModel
    import DrakkarTestSupport
    import Foundation
    import Testing

    /// The real power assertion of this Mac, as `pmset -g assertions` lists it: taken while an agent works, gone after.
    ///
    /// It holds the Mac awake for a moment, so it runs only when asked: `DRAKKAR_LIVE_POWER=1`.
    @Suite(
        "Keeping this Mac awake for real",
        .enabled(if: ProcessInfo.processInfo.environment["DRAKKAR_LIVE_POWER"] != nil)
    )
    struct LivePowerAssertionTests {
        /// The assertions `pmset` lists for this process.
        func assertions() throws -> String {
            let pmset = Process()
            pmset.executableURL = URL(filePath: "/usr/bin/pmset")
            pmset.arguments = ["-g", "assertions"]
            let output = Pipe()
            pmset.standardOutput = output
            try pmset.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            pmset.waitUntilExit()
            let pid = "pid \(ProcessInfo.processInfo.processIdentifier)("
            let lines = (String(bytes: data, encoding: .utf8) ?? "").split(separator: "\n")
            return lines.filter { $0.contains(pid) }.joined(separator: "\n")
        }

        @Test("An agent at work takes PreventUserIdleSystemSleep under its reason; its turn's end releases it")
        func pmsetSeesTheHold() async throws {
            let hold = PowerAssertionHold()
            defer { hold.release() }
            let engine = HostEngine.userMacForTests(
                identity: HostEngine.Identity(hostId: HostID(rawValue: UUID().uuidString), build: "test-build"),
                platform: HoldingPlatform(sleepHold: hold),
                storage: .inMemory,
                adapters: HostAgentAdapters(
                    [ClaudeHostAdapter(folders: InProcessHost.noClaude)],
                    registry: AgentRegistry([])
                ),
                keepAwake: KeepAwake(enabled: true),
                seams: HostEngine.TestSeams(awakeReleaseDelay: .zero)
            )
            let session = "55555555-5555-4555-8555-555555555555"
            #expect(try !assertions().contains("Drakkar"))
            _ = await engine.receiveHook(TestHooks.request("UserPromptSubmit", agent: "pane-1", session: session))
            #expect(hold.isHeld)
            let held = try assertions()
            #expect(held.contains("PreventUserIdleSystemSleep") && held.contains("Drakkar: 1 agent working"), "\(held)")
            _ = await engine.receiveHook(TestHooks.request("Stop", agent: "pane-1", session: session))
            #expect(!hold.isHeld)
            #expect(try !assertions().contains("Drakkar"))
        }
    }
#endif
