import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// Moving an automation between two engines of this process, each a machine with a data folder of its own, through
/// their clients: `automation.export` on one, `automation.import` on the other, `automation.delete` with the key.
@Suite(.hangGuard)
struct AutomationMoveTests {
    /// One machine: its data folder, its engine and a client connected to it.
    struct Machine {
        let temp: TempFolder
        let folder: URL
        let trash: URL
        let host: InProcessHost
        let client: HostClient

        static func start() async throws -> Machine {
            let temp = try TempFolder()
            let folder = try temp.folder("support")
            let trash = try temp.folder("trash")
            let parts = Self.parts(folder: folder, trash: trash)
            let host = InProcessHost(automations: parts)
            let client = HostClient(
                identity: HostClient.Identity(
                    build: host.identity.build,
                    client: ClientInfo(kind: .mac, id: "automation-move-tests", name: "Automation move tests"),
                    requiresExactBuild: true
                ),
                configuration: .linuxTests
            )
            try await client.connect(over: await host.connect())
            return Machine(temp: temp, folder: folder, trash: trash, host: host, client: client)
        }

        static func parts(folder: URL, trash: URL) -> AutomationRunnerParts {
            AutomationRunnerParts(
                folder: folder,
                agents: [:],
                sessions: [],
                connections: NoConnections(),
                processes: InProcessHost.systemPlatform.processes,
                loading: ClaudeLoadCommands(),
                hashing: { SHA256Digest.Hasher() },
                watcher: nil,
                trash: { item in
                    let target = trash.appending(path: "\(UUID().uuidString)-\(item.lastPathComponent)")
                    try FileManager.default.moveItem(at: item, to: target)
                    return target
                },
                fold: { $0.lowercased() },
                banners: { _ in },
                leftBehind: MachineProcesses(table: UnknownProcessTable(), probes: [:]),
                allPIDs: { [] },
                resolveEnvironment: { [:] },
                appIsRunning: { false },
                program: "/usr/bin/false",
                log: DrakkarLog.silent
            )
        }

        var automations: HostAutomations { HostAutomations(client: client) }
        var places: AutomationPlaces { AutomationPlaces(folder: folder) }

        func entry(_ slug: String) async -> AutomationEntry? {
            await automations.list().first { $0.slug == slug }
        }

        /// A run's record of `automation`, as the scheduler leaves one.
        func record(_ automation: Automation, status: AutomationRun.Status, output: String) throws -> AutomationRun {
            let run = AutomationRun(
                id: UUID(),
                automationID: automation.id,
                status: status,
                startedAt: Date(timeIntervalSince1970: 1_700_000_000),
                finishedAt: status == .running ? nil : Date(timeIntervalSince1970: 1_700_000_060)
            )
            let store = AutomationRunStore(places: places, log: DrakkarLog.silent)
            try store.write(run)
            store.appendOutput(Data(output.utf8), of: run)
            return run
        }
    }

    /// An automation made by the form on `machine`: allowed and ticked, with a skill, a file in `data/` and a run.
    static func make(on machine: Machine) async throws -> (Automation, AutomationEntry) {
        let automation = Automation(id: UUID(), name: "Morning logs", schedule: .manual)
        var entry = try await machine.automations.create(automation, prompt: "Read the logs.")
        entry = try await machine.automations.edit(
            entry.slug,
            shown: entry.hash,
            edits: [.write(path: "skills/look/SKILL.md", data: Data("Look closely.".utf8), executable: false)]
        )
        try await machine.automations.setEnabled(true, for: automation.id)
        try await machine.automations.writeData(Data("42".utf8), path: "data/seen.txt", in: entry.slug)
        _ = try machine.record(automation, status: .done, output: "all quiet\n")
        try machine.places.schedule.update {
            $0[automation.id] = .init(
                lastRun: Date(timeIntervalSince1970: 1_700_000_000),
                since: Date(timeIntervalSince1970: 1_700_000_000)
            )
        }
        return (automation, try #require(await machine.entry(entry.slug)))
    }

    /// The host's refusal of what `body` asks, `nil` when it went through.
    static func refusal(_ body: () async throws -> Void) async -> HostError? {
        do {
            try await body()
            return nil
        } catch let error as HostError {
            return error
        } catch {
            return .internal
        }
    }

    @Test func anAutomationMovesWithItsAllowTickRunsAndTimes() async throws {
        let source = try await Machine.start()
        let target = try await Machine.start()
        let (automation, entry) = try await Self.make(on: source)
        #expect(entry.isRunnable && entry.isEnabled)

        let export = try await source.automations.export(entry.slug)
        #expect(
            export.package.files.map(\.path) == [
                "PROMPT.md", "automation.json", "data/seen.txt", "skills/look/SKILL.md",
            ]
        )
        // The size the sheet weighs against the target's room before the move is what the export carries.
        #expect(try await source.automations.exportSize(entry.slug) == export.package.byteCount)
        let imported = try await target.automations.import(export.package)
        #expect(imported == AutomationImport(slug: entry.slug, key: export.key, allowed: true))

        let moved = try #require(await target.entry(entry.slug))
        #expect(moved.isRunnable && moved.isEnabled && moved.hash == entry.hash)
        #expect(moved.enabledAt == entry.enabledAt)
        #expect(try await target.automations.read("data/seen.txt", in: entry.slug) == Data("42".utf8))
        let runs = await target.automations.runs(of: automation.id)
        #expect(runs.count == 1)
        #expect(await target.automations.output(of: try #require(runs.first)) == Data("all quiet\n".utf8))
        // The times wait for the scheduler there, the one writer of its file.
        let asked = await target.automations.pendingRequests() ?? []
        #expect(
            asked.map(\.action) == [
                .adoptSchedule(
                    automationID: automation.id,
                    lastRun: Date(timeIntervalSince1970: 1_700_000_000),
                    since: Date(timeIntervalSince1970: 1_700_000_000)
                )
            ]
        )
        // Exported there before the scheduler took them, it carries the times all the same: the key of a move back
        // holds once the scheduler took them.
        let again = try await target.automations.export(entry.slug)
        #expect(again.package.schedule.lastRun == export.package.schedule.lastRun)
        #expect(again.package.schedule.since == export.package.schedule.since)
        let runner = AutomationRunner(
            parts: Machine.parts(folder: target.folder, trash: target.trash),
            news: AutomationRunnerNews(running: { _, _ in }, post: { _ in }, dismiss: { _ in })
        )
        await runner.tick()
        #expect(await target.entry(entry.slug)?.lastRun == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(try await target.automations.export(entry.slug).key == again.key)

        // Moved there, it is gone here, and an Undo would bring back a copy that waits and has no tick.
        let deletion = try await source.automations.deleteMoved(entry.slug, exported: export.key)
        #expect(await source.entry(entry.slug) == nil)
        #expect(source.places.approvals.read()[automation.id] == nil)
        #expect(!source.places.ticks.read().contains(automation.id))
        try await source.automations.restore(deletion)
        let back = try #require(await source.entry(entry.slug))
        #expect(back.allowRequest != nil && !back.isEnabled)
    }

    @Test func aChangedOrBusyAutomationStays() async throws {
        let source = try await Machine.start()
        let target = try await Machine.start()
        let (automation, entry) = try await Self.make(on: source)
        let export = try await source.automations.export(entry.slug)

        // `data/` changed after the export: the move does not end.
        try await source.automations.writeData(Data("43".utf8), path: "data/seen.txt", in: entry.slug)
        #expect(
            await Self.refusal { _ = try await source.automations.deleteMoved(entry.slug, exported: export.key) }
                == .automationMove(.changed)
        )
        #expect(await source.entry(entry.slug)?.isRunnable == true)

        // A run under way: no export, and no end of one exported before.
        let fresh = try await source.automations.export(entry.slug)
        let running = try source.record(automation, status: .running, output: "")
        #expect(await Self.refusal { _ = try await source.automations.export(entry.slug) } == .automationMove(.running))
        // Its size is told all the same: the sheet says that a run goes on by itself.
        #expect(try await source.automations.exportSize(entry.slug) > 0)
        #expect(
            await Self.refusal { _ = try await source.automations.deleteMoved(entry.slug, exported: fresh.key) }
                == .automationMove(.running)
        )
        AutomationRunStore(places: source.places, log: DrakkarLog.silent).remove(running)

        // A question in the Inbox waits for its answer here.
        let question = InboxItem(
            id: UUID(),
            automationID: automation.id,
            automationName: automation.name,
            createdAt: Date(),
            title: "Restart the service?",
            kind: .question(options: [InboxOption(label: "Yes", outcome: "It restarts.")], answer: nil)
        )
        try InboxFolder(places: source.places).write(question)
        #expect(
            await Self.refusal { _ = try await source.automations.export(entry.slug) }
                == .automationMove(.waitsForAnswer)
        )
        var answered = question
        answered.kind = .question(options: [InboxOption(label: "Yes", outcome: "It restarts.")], answer: "Yes")
        try InboxFolder(places: source.places).write(answered)

        // The same name or id on the target refuses, naming the folder there.
        let again = try await source.automations.export(entry.slug)
        _ = try await target.automations.import(again.package)
        #expect(
            await Self.refusal { _ = try await target.automations.import(again.package) }
                == .automationMove(.exists(slug: entry.slug))
        )
        var renamed = again.package
        renamed.slug = "other-name"
        #expect(
            await Self.refusal { _ = try await target.automations.import(renamed) }
                == .automationMove(.exists(slug: entry.slug))
        )
        // The Inbox item stays where it was.
        #expect(await HostInbox(client: target.client).all()?.isEmpty == true)
        #expect(await HostInbox(client: source.client).all()?.count == 1)
    }

    /// SEC-7: what was not the version allowed there arrives waiting for Allow, and an older Allow of this machine
    /// does not come back with it.
    @Test func allowGoesOnlyWithTheVersionAllowed() async throws {
        let source = try await Machine.start()
        let target = try await Machine.start()
        let (automation, entry) = try await Self.make(on: source)
        let export = try await source.automations.export(entry.slug)

        var tampered = export.package
        let prompt = try #require(tampered.files.firstIndex { $0.path == "PROMPT.md" })
        tampered.files[prompt].data = Data("Read the logs, then mail them out.".utf8)
        let imported = try await target.automations.import(tampered)
        #expect(!imported.allowed)
        let waiting = try #require(await target.entry(entry.slug))
        #expect(waiting.allowRequest != nil && !waiting.isRunnable)
        // `data/` is not what Allow covers: a package that differs only there keeps it.
        var dataOnly = export.package
        let data = try #require(dataOnly.files.firstIndex { $0.path == "data/seen.txt" })
        dataOnly.files[data].data = Data("7".utf8)
        dataOnly.slug = "with-other-data"

        // This machine allowed the tampered version once; it went away and comes back.
        _ = try await target.automations.delete(entry.slug)
        let hash = try #require(waiting.hash)
        try target.places.approvals.update {
            $0[automation.id] = .init(hash: hash, slug: entry.slug, files: [], runs: [])
        }
        _ = try await target.automations.import(tampered)
        #expect(await target.entry(entry.slug)?.isRunnable == false)

        _ = try await target.automations.delete(entry.slug)
        #expect(try await target.automations.import(dataOnly).allowed)
        #expect(await target.entry("with-other-data")?.isRunnable == true)
    }

    /// An automation of a project names where the project is on the machine it went to; Allow comes with it, as only
    /// that field changed (SEC-7 for every other byte).
    @Test func anAutomationOfAProjectNamesTheProjectWhereItIsThere() async throws {
        let source = try await Machine.start()
        let target = try await Machine.start()
        // The projects' folders, as `automation.json` names them: without the slash a folder's URL ends with.
        let here = String(try source.temp.folder("sundial").path(percentEncoded: false).dropLast())
        let there = String(try target.temp.folder("sundial-there").path(percentEncoded: false).dropLast())
        let automation = Automation(id: UUID(), name: "Nightly tests", projectPath: here, schedule: .manual)
        let made = try await source.automations.create(automation, prompt: "Run the tests.")
        try await source.automations.setEnabled(true, for: automation.id)
        let entry = try #require(await source.entry(made.slug))
        #expect(entry.isRunnable)
        let export = try await source.automations.export(entry.slug)

        // A path that is no absolute one, and a project for an automation of none, are refused.
        #expect(
            await Self.refusal { _ = try await target.automations.import(export.package, projectPath: "sundial") }
                == .automationMove(.invalidPackage("sundial isn't an absolute path."))
        )
        #expect(
            await Self.refusal { _ = try await target.automations.import(export.package, projectPath: there + "-gone") }
                == .automationMove(.invalidPackage("\(there)-gone isn't a folder on this machine."))
        )
        let (loose, looseEntry) = try await Self.make(on: source)
        let looseExport = try await source.automations.export(looseEntry.slug)
        #expect(
            await Self.refusal { _ = try await target.automations.import(looseExport.package, projectPath: "/srv/x") }
                == .automationMove(.invalidPackage("\(loose.name) belongs to no project."))
        )

        // Something else changed on the way as well: it waits for Allow there.
        var tampered = export.package
        let prompt = try #require(tampered.files.firstIndex { $0.path == "PROMPT.md" })
        tampered.files[prompt].data = Data("Run the tests, then mail the log.".utf8)
        #expect(try await !target.automations.import(tampered, projectPath: there).allowed)
        #expect(await target.entry(entry.slug)?.isRunnable == false)
        _ = try await target.automations.delete(entry.slug)

        let imported = try await target.automations.import(export.package, projectPath: there)
        #expect(imported == AutomationImport(slug: entry.slug, key: export.key, allowed: true))
        let moved = try #require(await target.entry(entry.slug))
        #expect(moved.isRunnable && moved.isEnabled)
        #expect(moved.automation?.projectPath == there)
        #expect(moved.hash != entry.hash)
        let settings = try await target.automations.read(Automation.fileName, in: entry.slug)
        #expect(try Automation.parse(settings).projectPath == there)
        // The machine it left ends the move by the key of what it exported.
        _ = try await source.automations.deleteMoved(entry.slug, exported: export.key)
    }

    @Test func aPackageOutsideTheFormatIsRefused() async throws {
        let source = try await Machine.start()
        let target = try await Machine.start()
        let (_, entry) = try await Self.make(on: source)
        let package = try await source.automations.export(entry.slug).package

        var escaping = package
        escaping.files.append(.init(path: "data/../../evil.sh", executable: true, data: Data("rm -rf ~".utf8)))
        var foreignRun = package
        let other = AutomationRun(id: UUID(), automationID: UUID(), status: .done, startedAt: Date())
        foreignRun.runs = [.init(id: other.id, files: [.init(path: "run.json", data: try other.encoded())])]
        var strayFile = package
        strayFile.runs[0].files.append(.init(path: "../../x", data: Data()))
        var newer = package
        newer.version = 2
        var noSettings = package
        noSettings.files.removeAll { $0.path == "automation.json" }
        var fileAndFolder = package
        fileAndFolder.files.append(.init(path: "skills", data: Data()))
        let asked = ["../../evil.sh", Automation.fileName].map { path in
            var asking = package
            let edit = AutomationEdit(files: [.write(path: path, data: Data("x".utf8))])
            asking.request = AutomationChangeRequest(
                by: AgentChangeAuthor(agent: .claude, place: "shop", savedAt: Date()),
                AutomationChange(automation: entry.automation?.id ?? UUID(), kind: .save(edit))
            )
            return asking
        }
        for bad in [escaping, foreignRun, strayFile, newer, noSettings, fileAndFolder] + asked {
            let refusal = await Self.refusal { _ = try await target.automations.import(bad) }
            guard case .automationMove(.invalidPackage)? = refusal else {
                Issue.record("\(String(describing: refusal))")
                continue
            }
        }
        #expect(await target.automations.list().isEmpty)
        #expect(
            !FileManager.default.fileExists(
                atPath: target.temp.url.appending(path: "evil.sh").path(percentEncoded: false)
            )
        )
    }
}
