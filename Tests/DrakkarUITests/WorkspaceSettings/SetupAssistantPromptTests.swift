import DrakkarModel
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Ask claude to set up: the request")
struct SetupAssistantPromptTests {
    private static func settings(setup: String?, copy: [String]) -> WorkspaceSettingsSnapshot {
        WorkspaceSettingsSnapshot(
            source: .drakkar,
            setup: setup,
            teardown: nil,
            copy: copy,
            copyFromRepository: false,
            repositoryCommands: nil,
            isApproved: true,
            isSkipped: false
        )
    }

    private let prompt = SetupAssistant.prompt(
        current: Self.settings(setup: nil, copy: AgentDefinitions.known.registry.defaultCopy),
        agents: AgentDefinitions.known.registry
    )

    @Test("The request saves through Drakkar's tool with the arguments it takes, not by writing a file")
    func savesThroughTool() {
        #expect(prompt.contains("Save them with Drakkar's \(WorkspaceSettingsMCPTools.saveWorkspaceSettings) tool"))
        #expect(prompt.contains("not by writing a file"))
        #expect(!prompt.contains("Write \(WorkspaceConfig.relativePath)"))
        for key in ["setup", "full_setup", "teardown", "copy"] {
            #expect(prompt.contains("\"\(key)\""), "missing key \(key)")
        }
    }

    @Test("The request puts dependency folders in copy: agent copies get it and never run setup")
    func dependenciesInCopy() {
        #expect(prompt.contains("Put dependency folders such as vendor/ and node_modules/ in \"copy\""))
        #expect(prompt.contains("agent copies (the folders subagents work in) get \"copy\" but never run setup"))
        #expect(prompt.contains("Setup may still run the install to catch up with the lock file."))
    }

    @Test("The request keeps .claude/settings.local.json copied: a synced .claude/ never brings it")
    func settingsLocalInCopy() {
        #expect(prompt.contains("Keep .claude/settings.local.json in \"copy\" in the mode copy"))
        #expect(prompt.contains("a synced .claude/ never brings it."))
        #expect(ClaudeAgent.files.neverCarried.contains(".claude/settings.local.json"))
    }

    @Test("The request says how to choose copied or synced, what syncs or waits for Allow, and leaves presets")
    func modes() {
        #expect(prompt.contains("Each entry of \"copy\" has a mode. Copy (a plain string, the default)"))
        #expect(prompt.contains(#"Sync ({"path": "notes/", "mode": "sync"})"#))
        #expect(prompt.contains("Only one path can be synced, not a pattern and not one git tracks."))
        #expect(
            prompt.contains(
                "An entry of either mode that brings files git does not ignore is saved and waits for the user's "
                    + "Allow in Workspace settings, which keeps those files out of git on this Mac; until then new "
                    + "workspaces and agent copies do not get them. Tell the user, and leave .gitignore as it is."
            )
        )
        #expect(
            prompt.contains(
                "CLAUDE.md, .claude/, CLAUDE.local.md, AGENTS.md, .codex/, .agents/ and AGENTS.override.md are synced "
                    + "already: leave them unless"
            )
        )
    }

    @Test("The request ends with the settings the project has now, as JSON")
    func endsWithCurrentSettings() throws {
        let current = SetupAssistant.prompt(
            current: Self.settings(setup: "npm ci", copy: [".env*", "vendor/"]),
            agents: AgentDefinitions.known.registry
        )
        let marker = "Current settings: "
        let range = try #require(current.range(of: marker, options: .backwards))
        let json = try #require(current[range.upperBound...].data(using: .utf8))
        let object = try #require(try JSONSerialization.jsonObject(with: json) as? [String: Any])
        #expect(object["setup"] as? String == "npm ci")
        #expect(object["teardown"] is NSNull)
        #expect(object["full_setup"] is NSNull)
        #expect(object["copy"] as? [String] == [".env*", "vendor/"])

        var synced = Self.settings(setup: nil, copy: [".env*"])
        synced.sync = ["notes"]
        synced.fullSetup = "bash .drakkar/workspace/db-from-main.sh"
        let withSync = SetupAssistant.prompt(current: synced, agents: AgentDefinitions.known.registry)
        let expected =
            #"{"copy":[".env*",{"mode":"sync","path":"notes"}],"full_setup":"bash .drakkar/workspace/db-from-main.sh","#
            + #""setup":null,"teardown":null}"#
        #expect(withSync.hasSuffix(expected))
    }

    @Test("The request shares the main checkout's services and gives each workspace its own data stores")
    func servicesAndDatabase() {
        #expect(prompt.contains("Reuse the services the main checkout already runs"))
        #expect(prompt.contains("do not start a second copy of the stack"))
        #expect(prompt.contains("For each data store the project uses (an SQL database, ClickHouse, a document store"))
        #expect(prompt.contains("give each workspace its own one on the shared server"))
        #expect(prompt.contains("create it in setup with that store's own tools"))
        #expect(prompt.contains("<app>_$\(WorkspaceEnvironment.key)"))
        #expect(prompt.contains("<app>_test_$\(WorkspaceEnvironment.key) for tests"))
        #expect(prompt.contains("Teardown drops only data stores whose names contain $\(WorkspaceEnvironment.key)"))
        #expect(!prompt.contains("create and fill them in setup"))
    }

    @Test(
        "The request keeps setup light and puts real data and the whole stack in full_setup, a .drakkar/workspace/ script"
    )
    func lightSetup() {
        #expect(prompt.contains("Keep setup light: the structure (copied from the main checkout when that is faster"))
        #expect(prompt.contains("e.g. a schema-only dump) and reference data only"))
        #expect(prompt.contains("the test store gets the structure only, no data."))
        #expect(
            prompt.contains("\"full_setup\" (heavy steps a ready workspace runs only when the user or an agent asks)")
        )
        #expect(prompt.contains("Heavy steps go to \"full_setup\" as a script in .drakkar/workspace/"))
        #expect(prompt.contains("a copy of the main checkout's real data, the whole stack for end-to-end tests."))
        #expect(prompt.contains("it also removes what full setup made, whether or not it ran."))
        #expect(!prompt.contains("separate script in .drakkar/workspace/"))
    }

    @Test("The request does the obvious and asks the user only at real forks, in one message, with a recommendation")
    func questionsAtForks() {
        #expect(prompt.contains("\nQuestions\n- Do what the project makes obvious without asking."))
        #expect(
            prompt.contains("Ask the user only at real forks, all in one message, each with the option you recommend")
        )
        for fork in [
            "whether workspaces need the main checkout's real data",
            "a separate stack when the shared one cannot be used",
            "whether a workspace runs background workers", "code or config changes to isolate workspaces",
        ] {
            #expect(prompt.contains(fork), "missing fork \(fork)")
        }
    }

    @Test("The request takes ports from the workspace's block, never from its index")
    func ports() {
        let block = PortBlockAllocator.standard.blockSize
        #expect(prompt.contains("$\(WorkspaceEnvironment.portCount) (\(block)) free ports"))
        #expect(prompt.contains("starting at $\(WorkspaceEnvironment.portBase)"))
        #expect(prompt.contains("$\(WorkspaceEnvironment.port) is the same first port"))
        #expect(prompt.contains("never compute ports from $\(WorkspaceEnvironment.index)"))
    }

    @Test("The request copies the main checkout's .env and only rewrites the workspace's own values")
    func copiesWorkingEnv() {
        #expect(prompt.contains("Put the main checkout's untracked env files (.env and the like) in \"copy\""))
        #expect(prompt.contains("it starts from the example only when the main checkout has no .env"))
        #expect(!prompt.contains(".env from its example"))
        #expect(
            prompt.contains(
                "An env file git does not ignore waits for the user's Allow, and workspaces do not get it until then: "
                    + "ask the user to press Allow in Workspace settings, and call try_workspace_setup only after it."
            )
        )
    }

    @Test("The request keeps background work off, asks for stores only the project uses, puts risks first")
    func backgroundWorkAndAnswer() {
        #expect(prompt.contains("Background work stays off in a workspace unless the user asks"))
        #expect(prompt.contains("For each data store the project uses"))
        #expect(!prompt.contains("If the project uses a database"))
        #expect(prompt.contains("\nYour answer\n- First what the user must do or watch out for"))
        #expect(prompt.contains("whether the main checkout's own tests can reach its development database"))
    }

    @Test("The request asks for a setup as simple and fast as the project allows")
    func simpleAndFast() {
        #expect(prompt.contains("Keep it as simple and fast as the project allows"))
        #expect(prompt.contains("prefer what \"copy\" clones over reinstalling"))
    }

    @Test(
        "The request asks before editing code and puts helper scripts in .drakkar/workspace/, out of copy, Drakkar's to carry"
    )
    func asksBeforeEditing() {
        #expect(prompt.contains("list the exact changes and ask before editing application code"))
        #expect(
            prompt.contains(
                "Put helper scripts in .drakkar/workspace/ and leave it out of \"copy\": Drakkar decides whether git sees it "
                    + "and brings it into every workspace and agent copy. Never edit .git/info/exclude."
            )
        )
        #expect(!prompt.contains("leave .git/info/exclude alone"))
        #expect(prompt.contains("idempotent"))
    }

    @Test("The request checks the saved setup with a trial workspace, takes values from the project's configuration")
    func trialAndConfiguration() {
        #expect(
            prompt.contains(
                "\nCheck\n- Once the user has allowed the saved commands and copy entries, call try_workspace_setup"
            )
        )
        #expect(prompt.contains("If it fails, fix the settings and try again until it passes."))
        #expect(prompt.contains("how the trial run went"))
        #expect(prompt.contains("Teardown runs after Delete, also for the trial run, in the deleted folder"))
        #expect(!prompt.contains("a couple of minutes"))
        #expect(prompt.contains("from the project's own configuration and write the workspace's own into it"))
        for stack in [".env for Laravel", "package.json and .env for Node", "application.yml", "pyproject.toml"] {
            #expect(prompt.contains(stack), "missing stack \(stack)")
        }
        #expect(prompt.contains("Never hardcode them in a script."))
        #expect(!prompt.contains("Projects of a folder"))
    }

    @Test("Every variable the request names is one Drakkar sets for a workspace")
    func variablesExist() throws {
        let known: Set<String> = [
            WorkspaceEnvironment.workspace, WorkspaceEnvironment.index, WorkspaceEnvironment.key,
            WorkspaceEnvironment.port, WorkspaceEnvironment.portBase, WorkspaceEnvironment.portCount,
        ]
        let named = Set(prompt.matches(of: /\$([A-Z_]+)/).map { String($0.output.1) })
        #expect(!named.isEmpty)
        #expect(named.subtracting(known).isEmpty, "unknown: \(named.subtracting(known).sorted())")
    }

    // MARK: A folder of several repositories

    private static let folderPlaces = ["auth", "xyz-backend", "xyz-local-docker"]

    @Test("The request about a project of a folder names it and the folder, saves with its name, lists the places")
    func projectOfFolder() {
        let prompt = SetupAssistant.prompt(
            project: "xyz-backend",
            folder: "xyz",
            places: Self.folderPlaces,
            agents: AgentDefinitions.known.registry
        )
        #expect(
            prompt.hasPrefix(
                "Set up Drakkar workspaces for the project xyz-backend of the folder xyz, a folder of several "
                    + "repositories. Save them with Drakkar's save_workspace_settings tool with \"project\": "
                    + "\"xyz-backend\", not by writing a file: \"setup\""
            )
        )
        #expect(
            prompt.contains(
                "\n" + WorkspaceSetupGuide.rules(agents: AgentDefinitions.known.registry) + "\n\n"
                    + WorkspaceSetupGuide.folderRules
            )
        )
        #expect(prompt.hasSuffix("\n\nProjects of xyz by place:\n0 auth\n1 xyz-backend\n2 xyz-local-docker"))
    }

    @Test("The request about all projects of a folder saves each by name and gives each its place and settings")
    func allProjectsOfFolder() throws {
        let prompt = SetupAssistant.prompt(
            allProjectsOf: "xyz",
            places: Self.folderPlaces,
            settings: [
                ("xyz-backend", Self.settings(setup: "composer install", copy: [".env"])),
                ("auth", Self.settings(setup: nil, copy: [])),
            ],
            agents: AgentDefinitions.known.registry
        )
        #expect(
            prompt.hasPrefix(
                "Set up Drakkar workspaces for each project of the folder xyz, a folder of several repositories. "
                    + "Save each project's with Drakkar's save_workspace_settings tool with its name in "
                    + "\"project\", not by writing a file:"
            )
        )
        #expect(
            prompt.contains(
                "\n" + WorkspaceSetupGuide.rules(agents: AgentDefinitions.known.registry) + "\n\n"
                    + WorkspaceSetupGuide.folderRules + "\n\n"
            )
        )
        let lines = try #require(
            prompt.components(separatedBy: "Projects of xyz by place, with their current settings:\n").last
        )
        .components(separatedBy: "\n")
        #expect(
            lines == [
                #"0 auth: {"copy":[],"full_setup":null,"setup":null,"teardown":null}"#,
                #"1 xyz-backend: {"copy":[".env"],"full_setup":null,"setup":"composer install","teardown":null}"#,
                "2 xyz-local-docker: not read yet",
            ]
        )
    }

    @Test(
        "A folder's projects are each set up as one, on shared infrastructure, connected only as in the main checkout"
    )
    func folderRules() {
        let rules = WorkspaceSetupGuide.folderRules
        #expect(rules.hasPrefix("Projects of a folder\n- "))
        #expect(rules.contains("Set up each project as if it were alone, with its own settings."))
        #expect(rules.contains("Infrastructure is shared, one per Mac, run from the main checkout"))
        #expect(rules.contains("A workspace gets only its own database or prefix on it"))
        #expect(rules.contains("never start the same containers for each workspace"))
        #expect(
            rules.contains("A project that only runs that infrastructure (a docker-compose repository) gets no setup")
        )
        #expect(rules.contains("Whatever runs a project's code is the workspace's own: from its folder, on its ports"))
        #expect(rules.contains("Connect projects only where they are connected in the main checkout"))
        #expect(rules.contains("to one not in it, the one the main checkout runs"))
        #expect(rules.contains("Where the main checkout is unclear (a frontend that talks to a remote backend), ask."))
        #expect(rules.contains("List the code changes each project needs to isolate workspaces"))
        #expect(rules.contains("and ask before making them"))
    }

    @Test("A folder's projects learn the workspace's projects, their own ten ports and names from the workspace key")
    func folderVariables() {
        let rules = WorkspaceSetupGuide.folderRules
        #expect(rules.contains("$\(WorkspaceEnvironment.projects) lists them, one name per line in the folder's order"))
        #expect(rules.contains("Each project gets ten ports of its own: $\(WorkspaceEnvironment.port) and"))
        #expect(rules.contains("A neighbour's ten start at $\(WorkspaceEnvironment.groupPortBase) + 10 * its place"))
        #expect(rules.contains("A project's folder in a workspace has the same name as in the main checkout"))
        #expect(rules.contains("never name containers, compose projects (COMPOSE_PROJECT_NAME"))
        #expect(rules.contains("or volumes after the folder: take the names from $\(WorkspaceEnvironment.key)."))
        let known: Set<String> = [
            WorkspaceEnvironment.workspace, WorkspaceEnvironment.index, WorkspaceEnvironment.key,
            WorkspaceEnvironment.port, WorkspaceEnvironment.portBase, WorkspaceEnvironment.portCount,
            WorkspaceEnvironment.projects, WorkspaceEnvironment.groupPortBase,
        ]
        let request = WorkspaceSetupGuide.request(allProjectsOf: "xyz", agents: AgentDefinitions.known.registry)
        let named = Set(request.matches(of: /\$([A-Z_]+)/).map { String($0.output.1) })
        #expect(named.isSuperset(of: [WorkspaceEnvironment.projects, WorkspaceEnvironment.groupPortBase]))
        #expect(named.subtracting(known).isEmpty, "unknown: \(named.subtracting(known).sorted())")
    }

    @Test("Ask on a project of a folder opens the tab in the folder's main checkout with the request about it")
    func askOnFolderProject() async throws {
        let folder = try BenchProject(name: "xyz")
        defer { folder.remove() }
        for name in ["auth", "xyz-backend"] {
            try await folder.run(["init", "-q", "-b", "main", name])
            try await folder.run(["-C", name, "commit", "-q", "--allow-empty", "-m", "initial"])
        }
        let root = folder.store
        await root.refreshRepository()
        defer { root.members.forEach { $0.close() } }
        let backend = try #require(root.members.first { $0.project.name == "xyz-backend" })
        #expect(root.isPlainRoot)

        let about = SetupAssistant.prompt(for: backend)
        #expect(
            about.hasPrefix(
                WorkspaceSetupGuide.request(
                    project: "xyz-backend",
                    folder: "xyz",
                    agents: AgentDefinitions.known.registry
                )
            )
        )
        #expect(about.contains("Projects of xyz by place:\n0 auth\n1 xyz-backend\n\nCurrent settings: {"))
        let all = SetupAssistant.prompt(for: root)
        #expect(
            all.hasPrefix(WorkspaceSetupGuide.request(allProjectsOf: "xyz", agents: AgentDefinitions.known.registry))
        )
        #expect(all.contains("Projects of xyz by place, with their current settings:\n0 auth: {"))
        #expect(all.contains("\n1 xyz-backend: {"))

        SetupAssistant.ask(in: backend)
        let tab = try #require(root.tabs.last)
        #expect(tab.customTitle == "workspace setup")
        #expect(tab.workspacePath == root.main.path)
        #expect(backend.tabs.isEmpty)
    }

    @Test("Ask claude to fix names the project, workspace and code, then its output and settings")
    func fixOneProject() {
        let fix = SetupFix(
            workspace: "auth",
            folderOfSeveral: false,
            projects: [
                SetupFix.Project(
                    name: "shop",
                    code: 1,
                    output: "SQLSTATE[HY000] [1049] Unknown database 'app_auth'",
                    settings: Self.settings(setup: "php artisan migrate", copy: [".env"])
                )
            ]
        )
        let prompt = SetupAssistant.prompt(fixing: fix)
        #expect(prompt.hasPrefix("Setup of shop failed in auth (code 1). Fix it: its output and settings are below.\n"))
        #expect(
            prompt.contains("Change its settings with Drakkar's save_workspace_settings tool, not by writing a file")
        )
        #expect(prompt.contains("read workspace_setup_guide first"))
        #expect(
            prompt.contains(
                "wait for the Allow, then run the setup again with run_workspace_setup with \"workspace\": \"auth\","
            )
        )
        #expect(!prompt.contains("\"project\""))
        #expect(
            prompt.contains(
                "If it failed because a file of the copy list is missing that waits for the user's Allow "
                    + "(workspace_settings names it under waiting_for_allow), do not change the setup: ask the user to "
                    + "press Allow in Workspace settings. auth was made without the file"
            )
        )
        #expect(prompt.contains("Output of shop's setup:\nSQLSTATE[HY000] [1049] Unknown database 'app_auth'"))
        #expect(
            prompt.hasSuffix(
                #"Current settings of shop: {"copy":[".env"],"full_setup":null,"setup":"php artisan migrate","teardown":null}"#
            )
        )
    }

    @Test("Ask claude to fix in a workspace of several saves each failed project by name and lists each one's output")
    func fixFolderProjects() {
        let one = SetupFix(
            workspace: "auth",
            folderOfSeveral: true,
            projects: [SetupFix.Project(name: "xyz-backend", code: 1, output: "boom", settings: nil)]
        )
        let prompt = SetupAssistant.prompt(fixing: one)
        #expect(prompt.hasPrefix("Setup of xyz-backend failed in auth (code 1). Fix it:"))
        #expect(
            prompt.contains("save_workspace_settings tool with \"project\": \"xyz-backend\", not by writing a file")
        )
        #expect(prompt.contains("run_workspace_setup with \"workspace\": \"auth\" (\"project\" runs one project's)"))
        #expect(prompt.hasSuffix("Current settings of xyz-backend: not read yet"))

        var two = one
        two.projects.append(SetupFix.Project(name: "admin", code: 2, output: "", settings: nil))
        let both = SetupAssistant.prompt(fixing: two)
        #expect(
            both.hasPrefix(
                "Setup of xyz-backend and admin failed in auth. Fix them: their output and settings are below.\n"
            )
        )
        #expect(
            both.contains(
                "Change each one's settings with Drakkar's save_workspace_settings tool with its name in \"project\""
            )
        )
        #expect(both.contains("Output of xyz-backend's setup:\nboom"))
        #expect(both.contains("Output of admin's setup:\n(it printed nothing)"))
    }
}
