import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

extension HostSuites {
    /// The automations of a Linux host's daemon, with no Mac connected.
    ///
    /// Its scheduler runs them by their schedule; each run goes in a process of its own, which outlives the daemon's
    /// handover and the daemon itself; what they leave is this machine's own. The agent is a fake Claude Code the host
    /// keeps as its own, which the daemon does not update. Each test has a home of its own.
    @Suite(HangGuard(looks: 2400))
    struct AutomationDaemonTests {
        @Test func runOutlivesTheHandoverAndItsDaemon() async throws {
            for machine in try LinuxMachines.require() {
                let home = try await FreshHome(on: machine).withFakeClaude()
                let old = try await home.install(as: "old")
                let new = try await home.install(as: "new")
                let client = home.client()
                let before = try await client.connect(over: try home.proxy(program: old))
                let automation = try await Self.make("Night build", schedule: .manual, on: client)
                // The agent holds on until the test lets it finish.
                try await home.hold(true)
                _ = try await HostAutomations(client: client).request(.runNow(automationID: automation.id))
                let first = try await Self.running(automation, on: client)
                await client.disconnect()
                let processes = try await home.processes(of: old, running: "automation-run")
                #expect(processes.count == 1, "\(machine)")
                // What the automations leave is this machine's own, not the home's.
                let placed = try await home.run(
                    "test -d \(home.machineFolder)/state/automations "
                        + "&& test -d \(home.machineFolder)/state/automation-runs "
                        + "&& test ! -e '\(home.hostFolder)/state/automations'"
                )
                #expect(placed.status == 0, "\(machine)")

                let replace = try await home.run("'\(new)' daemon --replace --detach")
                #expect(replace.status == 0, "\(machine) \(replace.errors)")
                let tookOver = await eventually {
                    (try? await home.handshake(program: new)).map { $0.runId != before.runId } ?? false
                }
                #expect(tookOver, "\(machine)")
                #expect(
                    await eventually { (try? await home.processes(of: old, running: "daemon"))?.isEmpty == true },
                    "\(machine)"
                )
                // The old daemon is gone; the run goes on in its own process, as the new daemon reads it.
                #expect(try await home.isRunning(try #require(processes.first)), "\(machine)")
                let next = home.client()
                _ = try await next.connect(over: try home.proxy(program: new))
                #expect(await HostAutomations(client: next).find(first.id)?.status == .running, "\(machine)")
                try await home.hold(false)
                let done = try await Self.ended(first, on: next)
                #expect(done.status == .done, "\(machine) \(done.reason ?? "")")
                #expect(await HostAutomations(client: next).result(of: done) == FreshHome.fakeClaudeText, "\(machine)")
                let item = try await Self.item(of: first, on: next)
                #expect(item.body == FreshHome.fakeClaudeText, "\(machine)")
                #expect(await Self.tells(of: item, on: next), "\(machine)")

                // A run that ends while no daemon runs keeps its result; the next daemon tells of it.
                try await home.hold(true)
                _ = try await HostAutomations(client: next).request(.runNow(automationID: automation.id))
                let second = try await Self.running(automation, on: next, after: first)
                await next.disconnect()
                try await home.signal("TERM", to: try await home.processes(of: new, running: "daemon"))
                #expect(
                    await eventually { (try? await home.processes(of: new, running: "daemon"))?.isEmpty == true },
                    "\(machine)"
                )
                try await home.hold(false)
                #expect(
                    await eventually(looks: 600, every: .milliseconds(100)) {
                        (try? await home.processes(of: nil, running: "automation-run"))?.isEmpty == true
                    },
                    "\(machine)"
                )
                let last = home.client()
                _ = try await last.connect(over: try home.proxy(program: new))
                let kept = try #require(await HostAutomations(client: last).find(second.id))
                #expect(kept.status == .done, "\(machine) \(kept.reason ?? "")")
                let secondItem = try await Self.item(of: second, on: last)
                #expect(await Self.tells(of: secondItem, on: last), "\(machine)")

                // The user's Stop reaches a run the daemon took over from another.
                try await home.hold(true)
                _ = try await HostAutomations(client: last).request(.runNow(automationID: automation.id))
                let third = try await Self.running(automation, on: last, after: second)
                await last.disconnect()
                try await home.signal("TERM", to: try await home.processes(of: new, running: "daemon"))
                #expect(
                    await eventually { (try? await home.processes(of: new, running: "daemon"))?.isEmpty == true },
                    "\(machine)"
                )
                let stopper = home.client()
                _ = try await stopper.connect(over: try home.proxy(program: new))
                _ = try await HostAutomations(client: stopper).request(.stop(runID: third.id))
                let stopped = try await Self.ended(third, on: stopper)
                #expect(stopped.status == .stopped && stopped.reason == "You stopped it.", "\(machine)")
                try await home.hold(false)
                await stopper.disconnect()
                await home.remove()
            }
        }

        @Test func scheduledRunGoesWithNoClient() async throws {
            for machine in try LinuxMachines.require() {
                // A tick each half second: the run starts within one of the minute it is due.
                let home = try await FreshHome(on: machine)
                    .with(environment: ["DRAKKAR_HOST_AUTOMATION_TICK_MS": "500"])
                    .withFakeClaude()
                let client = home.client()
                _ = try await client.connect(over: try home.proxy())
                let every = try AutomationCron(parsing: "* * * * *")
                let automation = try await Self.make("Every minute", schedule: .custom(every), on: client)
                try await HostAutomations(client: client).setEnabled(true, for: automation.id)
                await client.disconnect()

                // Nobody connected: the daemon runs it when its minute comes.
                let ran = await eventually(looks: 100, every: .seconds(1)) {
                    let found = try? await home.run(
                        "grep -l '\"done\"' \(home.machineFolder)/state/automation-runs/*/*/run.json"
                    )
                    return found?.status == 0
                }
                #expect(ran, "\(machine)")
                let later = home.client()
                _ = try await later.connect(over: try home.proxy())
                let run = try #require(await HostAutomations(client: later).runs(of: automation.id).first)
                #expect(run.status == .done && run.summary == "digest in Inbox", "\(machine) \(run.reason ?? "")")
                let item = try await Self.item(of: run, on: later)
                #expect(item.body == FreshHome.fakeClaudeText && item.automationName == "Every minute", "\(machine)")
                #expect(await Self.tells(of: item, on: later), "\(machine)")
                await later.disconnect()
                // The fake is all the Claude Code there is: the daemon fetched no other.
                let versions = try await home.run("ls '\(home.hostFolder)/claude/versions'")
                let installed = versions.output.split(separator: "\n").map(String.init)
                #expect(installed == [FreshHome.fakeClaudeVersion], "\(machine)")
                await home.remove()
            }
        }

        /// Makes an automation through `client` that leaves its result in the Inbox.
        static func make(
            _ name: String,
            schedule: AutomationSchedule,
            on client: HostClient
        ) async throws -> Automation {
            var automation = Automation(id: UUID(), name: name, schedule: schedule)
            automation.showInInbox = .always
            _ = try await HostAutomations(client: client).create(automation, prompt: "Build it.")
            return automation
        }

        /// The automation's newest run, once it is under way with its agent's session: not `previous`.
        static func running(
            _ automation: Automation,
            on client: HostClient,
            after previous: AutomationRun? = nil
        ) async throws -> AutomationRun {
            var found: AutomationRun?
            let started = await eventually(looks: 600, every: .milliseconds(100)) {
                found = await HostAutomations(client: client).runs(of: automation.id).first
                return found.map { $0.id != previous?.id && $0.status == .running && $0.sessionID != nil } ?? false
            }
            guard started, let found else {
                throw FixtureError(description: "No run under way: \(String(describing: found))")
            }
            return found
        }

        /// The run's Inbox item, once it is written: a moment after its record ends.
        static func item(of run: AutomationRun, on client: HostClient) async throws -> InboxItem {
            var found: InboxItem?
            _ = await eventually(looks: 300, every: .milliseconds(100)) {
                found = await HostInbox(client: client).all()?.first { $0.runID == run.id }
                return found != nil
            }
            guard let found else { throw FixtureError(description: "The run left no Inbox item.") }
            return found
        }

        /// Whether the host's journal of notices tells of the item, which the scheduler posts once the run's process
        /// ended, or at its start when it ended meanwhile.
        static func tells(of item: InboxItem, on client: HostClient) async -> Bool {
            await eventually(looks: 300, every: .milliseconds(100)) {
                let notices = try? await HostNoticeList(client: client).standing(after: nil).notices
                return notices?.contains { $0.inboxItem == item.id } == true
            }
        }

        /// The run once it ended.
        static func ended(_ run: AutomationRun, on client: HostClient) async throws -> AutomationRun {
            var found: AutomationRun?
            let ended = await eventually(looks: 600, every: .milliseconds(100)) {
                found = await HostAutomations(client: client).find(run.id)
                return found.map { $0.status != .running } ?? false
            }
            guard ended, let found else { throw FixtureError(description: "The run did not end.") }
            return found
        }
    }
}

extension FreshHome {
    /// The version of the fake Claude Code.
    static let fakeClaudeVersion = "2.1.317"
    /// What the fake Claude Code answers each prompt.
    static let fakeClaudeText = "Built on the server."

    /// The same home, its host keeping a fake Claude Code as its own and fetching no other.
    ///
    /// The fake answers in stream-json as `claude -p` does, after it waits for `hold` in the home to go.
    func withFakeClaude() async throws -> FreshHome {
        let home = with(environment: ["DRAKKAR_HOST_NO_CLAUDE_UPDATES": "1"])
        let script = """
            #!/bin/sh
            for argument in "$@"; do
                if [ "$argument" = --version ]; then
                    printf '%s (Claude Code)\\n' '\(Self.fakeClaudeVersion)'
                    exit 0
                fi
            done
            cat >/dev/null
            session=6f1c1a52-0b7e-4c43-9a8d-3f1e2d4c5b6a
            printf '{"type":"system","subtype":"init","session_id":"%s"}\\n' "$session"
            while [ -e '\(path)/hold' ]; do sleep 1; done
            text='\(Self.fakeClaudeText)'
            printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"%s"}]},"session_id":"%s"}\\n' "$text" "$session"
            printf '{"type":"result","subtype":"success","is_error":false,"result":"%s","session_id":"%s","usage":{"input_tokens":1,"output_tokens":1},"permission_denials":[]}\\n' "$text" "$session"

            """
        // Every platform's folder: the host takes the one of its machine.
        let versions = "\(hostFolder)/claude/versions/\(Self.fakeClaudeVersion)"
        let platforms = ["linux-x64", "linux-arm64", "linux-x64-musl", "linux-arm64-musl"]
        let line =
            "mkdir -p \(platforms.map { "'\(versions)/\($0)'" }.joined(separator: " ")) && "
            + "cat >'\(versions)/claude' <<'EOF'\n\(script)EOF\n"
            + platforms.map { "cp '\(versions)/claude' '\(versions)/\($0)/claude' && " }.joined()
            + "chmod +x '\(versions)'/*/claude && rm '\(versions)/claude'"
        let made = try await home.run(line)
        guard made.status == 0 else { throw FixtureError(description: "No fake Claude Code: \(made.errors)") }
        return home
    }

    /// Makes the fake Claude Code hold on before it answers, or lets it answer.
    func hold(_ isHolding: Bool) async throws {
        _ = try await run(isHolding ? "touch '\(path)/hold'" : "rm -f '\(path)/hold'")
    }
}
