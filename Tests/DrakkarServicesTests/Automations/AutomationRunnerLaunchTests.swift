import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

@Suite("The background program's launchd job")
struct AutomationRunnerLaunchTests {
    private struct Fixture {
        let temp: TempFolder
        let launchAgents: URL
        let control = FakeLaunchControl()
        let agent: AutomationLaunchAgent

        init(program: String = "/Applications/Drakkar.app/Contents/MacOS/Drakkar") throws {
            temp = try TempFolder()
            launchAgents = temp.url.appending(path: "LaunchAgents", directoryHint: .isDirectory)
            agent = AutomationLaunchAgent(
                bundleID: "dev.drakkar.test",
                launchAgents: launchAgents,
                program: program,
                control: control
            )
        }

        var isInstalled: Bool {
            FileManager.default.fileExists(atPath: agent.plist.path(percentEncoded: false))
        }
    }

    private func state(
        mode: AutomationRunMode = .always,
        hasTicks: Bool = true,
        isFromApp: Bool = true,
        usesStandardFolder: Bool = true
    ) -> AutomationLaunchState {
        AutomationLaunchState(
            mode: mode,
            hasTicks: hasTicks,
            isFromApp: isFromApp,
            usesStandardFolder: usesStandardFolder
        )
    }

    @Test("The plist starts the subcommand by absolute path every 60 s, lets a run finish, and holds no environment")
    func plist() throws {
        let fixture = try Fixture()
        let data = try fixture.agent.plistData()
        let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(plist["Label"] as? String == "dev.drakkar.test.automations")
        #expect(
            plist["ProgramArguments"] as? [String] == [
                "/Applications/Drakkar.app/Contents/MacOS/Drakkar", "schedule:run",
            ]
        )
        #expect(plist["StartInterval"] as? Int == 60)
        #expect(plist["ExitTimeOut"] as? Int == 3700)
        #expect(AutomationLaunchAgent.exitTimeOut > Int(AutomationRunner.runLimit.components.seconds))
        #expect(plist["EnvironmentVariables"] == nil)
        #expect(fixture.agent.plist.lastPathComponent == "dev.drakkar.test.automations.plist")
    }

    @Test("Installed only with Always, a tick, a .app and the user's own data folder")
    func installRules() async throws {
        let fixture = try Fixture()
        #expect(await fixture.agent.sync(state()) == .installed)
        #expect(fixture.isInstalled)
        #expect(fixture.control.calls == ["bootstrap"])

        for other in [state(mode: .whileOpen), state(mode: .off), state(hasTicks: false)] {
            let fresh = try Fixture()
            #expect(await fresh.agent.sync(other) == .removed)
            #expect(!fresh.isInstalled)
            #expect(!fresh.control.calls.contains("bootstrap"))
        }
    }

    @Test("A replaced data folder or a build outside a .app neither installs nor removes the user's job")
    func leavesOthersAlone() async throws {
        for other in [
            state(usesStandardFolder: false), state(isFromApp: false), state(hasTicks: false, isFromApp: false),
        ] {
            let fixture = try Fixture()
            try FileManager.default.createDirectory(at: fixture.launchAgents, withIntermediateDirectories: true)
            try Data("the user's job".utf8).write(to: fixture.agent.plist)
            fixture.control.set(status: .loaded)
            #expect(await fixture.agent.sync(other) == .leftAlone)
            #expect(fixture.control.calls.isEmpty)
            #expect(try String(contentsOf: fixture.agent.plist, encoding: .utf8) == "the user's job")
        }
    }

    @Test("The last tick going removes the job: out of launchd, then the file")
    func removedWithLastTick() async throws {
        let fixture = try Fixture()
        await fixture.agent.sync(state())
        #expect(await fixture.agent.sync(state(hasTicks: false)) == .removed)
        #expect(!fixture.isInstalled)
        #expect(fixture.control.calls == ["bootstrap", "bootout"])
    }

    @Test("A job bootout left loaded keeps its file and asks for a retry: Login Items would lose the job")
    func removeKeepsFileOfLoadedJob() async throws {
        let fixture = try Fixture()
        await fixture.agent.sync(state())
        fixture.control.refuseBootout()
        #expect(await fixture.agent.sync(state(hasTicks: false)) == .retryLater)
        #expect(fixture.isInstalled)
    }

    @Test("Syncing again changes nothing; a moved app rewrites the file and loads the job again")
    func pathCheck() async throws {
        let fixture = try Fixture()
        await fixture.agent.sync(state())
        #expect(await fixture.agent.sync(state()) == .installed)
        #expect(fixture.control.calls == ["bootstrap"])

        let moved = AutomationLaunchAgent(
            bundleID: "dev.drakkar.test",
            launchAgents: fixture.launchAgents,
            program: "/Users/me/Apps/Drakkar.app/Contents/MacOS/Drakkar",
            control: fixture.control
        )
        #expect(await moved.sync(state()) == .installed)
        #expect(fixture.control.calls == ["bootstrap", "bootout", "bootstrap"])
        let text = try String(contentsOf: fixture.agent.plist, encoding: .utf8)
        #expect(text.contains("/Users/me/Apps/Drakkar.app"))
    }

    @Test("A job turned off in Login Items is not put back, whatever bootstrap would do")
    func turnedOffInLoginItems() async throws {
        let fixture = try Fixture()
        fixture.control.turnOffInLoginItems()
        #expect(await fixture.agent.sync(state()) == .turnedOff)
        #expect(!fixture.control.calls.contains("bootstrap"))
    }

    @Test("The job's file ties it to the app, so Login Items shows the app's name and icon")
    func tiedToTheApp() async throws {
        let fixture = try Fixture()
        let plist = try PropertyListSerialization.propertyList(from: fixture.agent.plistData(), format: nil)
        let keys = try #require(plist as? [String: Any])
        #expect(keys["AssociatedBundleIdentifiers"] as? [String] == ["dev.drakkar.test"])
    }

    @Test("A leaving copy asks for a retry on the next tick; a refusal with no copy means Login Items")
    func refusals() async throws {
        let leaving = try Fixture()
        leaving.control.set(status: .leaving, bootstrapStatus: 5)
        #expect(await leaving.agent.sync(state()) == .retryLater)
        #expect(leaving.control.calls.isEmpty)
        leaving.control.set(status: .notLoaded, bootstrapStatus: 0)
        #expect(await leaving.agent.sync(state()) == .installed)

        let turnedOff = try Fixture()
        turnedOff.control.set(status: .notLoaded, bootstrapStatus: 5)
        #expect(await turnedOff.agent.sync(state()) == .turnedOff)
    }

    @Test("launchctl print tells a leaving copy from a loaded job and from none")
    func printParsing() {
        #expect(SystemLaunchControl.status(printStatus: 113, printed: "") == .notLoaded)
        #expect(SystemLaunchControl.status(printStatus: 0, printed: "state = running\n") == .loaded)
        #expect(SystemLaunchControl.status(printStatus: 0, printed: "state = SIGTERMed\n") == .leaving)
    }

    // MARK: - What the app asks

    private func control(
        _ fixture: Fixture,
        runner: FakeProcessRunner,
        ownsJob: Bool = true
    ) -> AutomationBackgroundControl {
        AutomationBackgroundControl(
            agent: fixture.agent,
            ownsJob: ownsJob,
            processes: runner,
            program: "/Applications/My Drakkar.app/Contents/MacOS/Drakkar"
        )
    }

    @Test("Always without ticks: there is no job, so Run now starts the subcommand, and that copy runs it")
    func runNowWithoutJob() async throws {
        let runnerFixture = try AutomationRunnerFixture()
        let entry = try await runnerFixture.make(ticked: false)
        let fixture = try Fixture()
        let processes = FakeProcessRunner()
        let control = control(fixture, runner: processes)
        fixture.control.set(kickstartStatus: 113)

        // The request goes through the host (`automation.request`); the control only wakes the program.
        try AutomationRequestFolder(folder: runnerFixture.support.url)
            .submit(.runNow(automationID: try runnerFixture.id(of: entry)), now: runnerFixture.clock.now)
        await control.wakeProgram()

        #expect(fixture.control.calls == ["kickstart"])
        let started = try #require(processes.requests.first)
        #expect(started.executable == "/bin/sh")
        // The path travels as an argument, whatever it holds: the script's text is fixed.
        #expect(started.arguments.suffix(2) == ["/Applications/My Drakkar.app/Contents/MacOS/Drakkar", "schedule:run"])
        #expect(!started.arguments[1].contains("My Drakkar"))

        let runner = runnerFixture.runner()
        await runner.tick()
        await runner.waitForRuns()
        #expect(runnerFixture.agent.requests.count == 1)
    }

    @Test("With a job launchd starts the copy: no subcommand by hand")
    func runNowWithJob() async throws {
        let fixture = try Fixture()
        let processes = FakeProcessRunner()
        fixture.control.set(kickstartStatus: 0)
        await control(fixture, runner: processes).wakeProgram()
        #expect(processes.requests.isEmpty)
        #expect(fixture.control.calls == ["kickstart"])
    }

    @Test("A launch on another data folder never starts the user's job, which has the same label")
    func runNowNotOurs() async throws {
        let fixture = try Fixture()
        let processes = FakeProcessRunner()
        fixture.control.set(kickstartStatus: 0)
        await control(fixture, runner: processes, ownsJob: false).wakeProgram()
        #expect(fixture.control.calls.isEmpty)
        #expect(processes.requests.count == 1)
    }

    @Test("Off: the job goes")
    func setOff() async throws {
        let fixture = try Fixture()
        await fixture.agent.sync(state())
        let outcome = await control(fixture, runner: FakeProcessRunner()).sync(state(mode: .off))
        #expect(outcome == .removed)
        #expect(fixture.control.calls.last == "bootout")
    }

    @Test("The mode starts as Always")
    func defaultMode() throws {
        let temp = try TempFolder()
        #expect(AutomationModeStore(folder: temp.url).read() == .always)
    }

    @Test("Looking whether the app holds the folder never empties its lock file")
    func instanceProbe() throws {
        let temp = try TempFolder()
        let folder = AppSupportFolder(url: temp.url)
        #expect(!InstanceLock.isHeld(folder))

        // A file left by a Drakkar long gone names a pid that is not a live process.
        let file = folder.file(InstanceLock.fileName)
        try Data("999999\n".utf8).write(to: file)
        #expect(!InstanceLock.isHeld(folder))
        #expect(try String(contentsOf: file, encoding: .utf8) == "999999\n")

        let claim = try InstanceLock.claim(folder)
        #expect(InstanceLock.isHeld(folder))
        let written = try String(contentsOf: file, encoding: .utf8)
        #expect(written == "\(getpid())\n")
        withExtendedLifetime(claim) {}
    }

    @Test("The binary's command line: subcommands parse, the app's arguments don't, wrong ones say how")
    func commandLine() {
        let id = UUID()
        #expect(AutomationCommand.parse(["Drakkar"]) == .app)
        #expect(AutomationCommand.parse(["Drakkar", "/Users/me/project"]) == .app)
        #expect(AutomationCommand.parse(["Drakkar", "schedule:run"]) == .command(.scheduleRun))
        #expect(
            AutomationCommand.parse(["Drakkar", "mcp:run", "--run", id.uuidString]) == .command(.mcpRun(runID: id))
        )
        #expect(AutomationCommand.parse(["Drakkar", "mcp:launch", "logs"]) == .command(.mcpLaunch(connection: "logs")))
        #expect(
            AutomationCommand.parse(["Drakkar", "mcp:ssh", "prod"]) == .command(.mcpSSH(connection: "prod", exec: nil))
        )
        #expect(
            AutomationCommand.parse(["Drakkar", "mcp:ssh", "prod", "--exec", "uptime"])
                == .command(.mcpSSH(connection: "prod", exec: "uptime"))
        )
        for wrong in [
            ["mcp:run"], ["mcp:run", "--run", "nope"], ["mcp:launch"], ["mcp:launch", "-x"], ["schedule:run", "x"],
        ] {
            guard case .invalid = AutomationCommand.parse(["Drakkar"] + wrong) else {
                Issue.record("\(wrong) should say how")
                continue
            }
        }
        for command in [
            AutomationCommand.scheduleRun, .mcpRun(runID: id), .mcpLaunch(connection: "logs"),
            .mcpSSH(connection: "prod", exec: nil), .mcpSSH(connection: "prod", exec: "uptime"),
        ] {
            #expect(AutomationCommand.parse(["Drakkar"] + command.arguments) == .command(command))
        }
    }
}
