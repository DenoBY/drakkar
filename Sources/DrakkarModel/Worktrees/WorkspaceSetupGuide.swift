/// How Drakkar wants a project's workspaces set up: the requests of Ask claude to set up and Ask claude to
/// fix, and the rules the `workspace_setup_guide` tool gives an agent before it saves settings.
package enum WorkspaceSetupGuide {
    /// Returns the rules `workspace_setup_guide` gives: ``rules(agents:)``, and in a folder of several
    /// repositories ``folderRules`` after them.
    ///
    /// - Parameters:
    ///   - folderOfSeveral: True in a folder of several repositories.
    ///   - agents: The agents whose files the rules name.
    /// - Returns: The rules.
    package static func guide(folderOfSeveral: Bool, agents: AgentRegistry) -> String {
        folderOfSeveral ? rules(agents: agents) + "\n\n" + folderRules : rules(agents: agents)
    }

    /// Returns the request Ask claude to set up starts with, before the current settings.
    ///
    /// - Parameter agents: The agents whose files the rules name.
    /// - Returns: The request.
    package static func request(agents: AgentRegistry) -> String {
        intro(
            of: "this project",
            saving: "Save them with Drakkar's \(WorkspaceSettingsMCPTools.saveWorkspaceSettings) tool"
        ) + "\n" + rules(agents: agents)
    }

    /// Returns the request of Ask claude to set up one project of a folder of several repositories, before the
    /// folder's projects and the project's current settings.
    ///
    /// - Parameters:
    ///   - project: The project's name, its folder's name in the folder of several.
    ///   - folder: The folder's name.
    ///   - agents: The agents whose files the rules name.
    /// - Returns: The request, ending with the rules of the folder's projects.
    package static func request(project: String, folder: String, agents: AgentRegistry) -> String {
        intro(
            of: "the project \(project) of the folder \(folder), a folder of several repositories",
            saving: "Save them with Drakkar's \(WorkspaceSettingsMCPTools.saveWorkspaceSettings) tool with "
                + "\"project\": \"\(project)\""
        ) + "\n" + rules(agents: agents) + "\n\n" + folderRules
    }

    /// Returns the request of Ask claude to set up every project of a folder of several repositories, before
    /// the folder's projects with their current settings.
    ///
    /// - Parameters:
    ///   - folder: The folder's name.
    ///   - agents: The agents whose files the rules name.
    /// - Returns: The request, ending with the rules of the folder's projects.
    package static func request(allProjectsOf folder: String, agents: AgentRegistry) -> String {
        intro(
            of: "each project of the folder \(folder), a folder of several repositories",
            saving: "Save each project's with Drakkar's \(WorkspaceSettingsMCPTools.saveWorkspaceSettings) tool "
                + "with its name in \"project\""
        ) + "\n" + rules(agents: agents) + "\n\n" + folderRules
    }

    /// Returns the request of Ask claude to fix: the first paragraph, before each failed project's output and
    /// current settings.
    ///
    /// - Parameters:
    ///   - workspace: The workspace's name as the tools give it.
    ///   - projects: The projects whose setup failed there, each with its exit status if it exited.
    ///   - folderOfSeveral: True for a workspace of a folder of several repositories, whose projects the
    ///     tools take by name.
    /// - Returns: The request.
    package static func fixRequest(
        workspace: String,
        projects: [(name: String, code: Int32?)],
        folderOfSeveral: Bool
    ) -> String {
        let names = WorkspaceTaskArguments.list(projects.map(\.name))
        let code = projects.count == 1 ? projects[0].code.map { " (code \($0))" } ?? "" : ""
        let one = projects.count == 1
        let save = WorkspaceSettingsMCPTools.saveWorkspaceSettings
        let run = WorkspaceSettingsMCPTools.runWorkspaceSetup
        let saving =
            folderOfSeveral
            ? "Change \(one ? "its" : "each one's") settings with Drakkar's \(save) tool with "
                + (one ? "\"project\": \"\(projects[0].name)\"" : "its name in \"project\"")
            : "Change its settings with Drakkar's \(save) tool"
        return "Setup of \(names) failed in \(workspace)\(code). Fix \(one ? "it: its" : "them: their") output and "
            + "settings are below.\n"
            + "\(saving), not by writing a file; read \(WorkspaceSettingsMCPTools.workspaceSetupGuide) first. Drakkar "
            + "runs changed commands only after the user allows them: tell the user, wait for the Allow, then run the "
            + "setup again with \(run) with \"workspace\": \"\(workspace)\""
            + (folderOfSeveral ? " (\"project\" runs one project's)" : "")
            + ", and repeat until it passes. If it failed because a file of the copy list is missing that waits for "
            + "the user's Allow (\(WorkspaceSettingsMCPTools.workspaceSettings) names it under waiting_for_allow), "
            + "do not change the setup: ask the user to press Allow in Workspace settings. \(workspace) was made "
            + "without the file, so once allowed copy it there from the main checkout and run the setup again. Once "
            + "it passes, Drakkar starts \(workspace)'s agent if it waits for the setup; leave its task to it."
    }

    /// What to set up and with which tool: the first paragraph of a request.
    private static func intro(of subject: String, saving: String) -> String {
        "Set up Drakkar workspaces for \(subject). \(saving), not by writing a file: \"setup\" (make a "
            + "fresh worktree ready to run), \"full_setup\" (heavy steps a ready workspace runs only when the user "
            + "or an agent asks), \"teardown\" (clean up after a workspace is deleted) and \"copy\" "
            + "(untracked files new workspaces get from the main checkout, each in the mode copy or sync).\n"
    }

    /// Returns the rules of a good setup, by section: copy, services and data, ports, teardown, questions,
    /// rules, the check, the answer.
    ///
    /// - Parameter agents: The agents whose files the rules name.
    /// - Returns: The rules.
    package static func rules(agents: AgentRegistry) -> String {
        "Copy\n"
            + "- Each entry of \"copy\" has a mode. Copy (a plain string, the default) is cloned when a workspace "
            + "or agent copy is made, and edits stay in the copy: dependencies such as vendor/ and node_modules/, "
            + "env files. Sync ({\"path\": \"notes/\", \"mode\": \"sync\"}) is for files git does not track whose "
            + "edits should come back to the parent when the workspace is merged, such as notes or docs kept out "
            + "of git; agent copies share the parent's through a link. Only one path can be synced, not a pattern "
            + "and not one git tracks.\n"
            + "- An entry of either mode that brings files git does not ignore is saved and waits for the user's "
            + "Allow in Workspace settings, which keeps those files out of git on this Mac; until then new "
            + "workspaces and agent copies do not get them. Tell the user, and leave .gitignore as it is.\n"
            + "- \(agents.rootsSentence(slash: true)) are synced already: leave them unless the user asks.\n"
            + "- Put dependency folders such as vendor/ and node_modules/ in \"copy\": they are cloned in seconds, "
            + "and agent copies (the folders subagents work in) get \"copy\" but never run setup. Setup may still "
            + "run the install to catch up with the lock file.\n"
            + "- Put the main checkout's untracked env files (.env and the like) in \"copy\", even when the "
            + "current settings lack them: they hold the working configuration and local keys that the example "
            + "lacks or has out of date. Setup then rewrites only the workspace's own values in them (database, "
            + "ports, URLs, prefixes); it starts from the example only when the main checkout has no .env. An env "
            + "file git does not ignore waits for the user's Allow, and workspaces do not get it until then: ask the "
            + "user to press Allow in Workspace settings, and call \(WorkspaceSettingsMCPTools.tryWorkspaceSetup) "
            + "only after it.\n"
            + ownSettingsRules(agents: agents)
            + "- Put helper scripts in .drakkar/workspace/ and leave it out of \"copy\": Drakkar decides whether git sees it "
            + "and brings it into every workspace and agent copy. Never edit .git/info/exclude.\n"
            + "\nServices and data\n"
            + "- Reuse the services the main checkout already runs (containers, database server, cache, queues); "
            + "do not start a second copy of the stack unless the project cannot share it.\n"
            + "- For each data store the project uses (an SQL database, ClickHouse, a document store, a search "
            + "index…), give each workspace its own one on the shared server, named from $DRAKKAR_WORKSPACE_KEY "
            + "(e.g. <app>_$DRAKKAR_WORKSPACE_KEY, and <app>_test_$DRAKKAR_WORKSPACE_KEY for tests), set it in the "
            + "workspace's env and create it in setup with that store's own tools.\n"
            + "- Keep setup light: the structure (copied from the main checkout when that is faster than building "
            + "it, e.g. a schema-only dump) and reference data only; the test store gets the structure only, no "
            + "data. Heavy steps go to \"full_setup\" as a script in .drakkar/workspace/ (e.g. bash .drakkar/workspace/db-from-main.sh): "
            + "a copy of the main checkout's real data, the whole stack for end-to-end tests. It gets the same "
            + "variables and ports as setup.\n"
            + "- Background work stays off in a workspace unless the user asks: schedulers, queue workers, "
            + "webhooks and polling of external services. The copied env holds the main checkout's keys, so a "
            + "second copy of them would act on the same outside accounts.\n"
            + "- A server or worker that setup starts must come back after the Mac or Docker restarts (e.g. a "
            + "restart policy); otherwise say which command starts it again.\n"
            + "\nPorts\n"
            + "- Each workspace has its own block of $DRAKKAR_PORT_COUNT (10) free ports starting at "
            + "$DRAKKAR_PORT_BASE ($PORT is the same first port); setup, full setup, teardown and every terminal of the "
            + "workspace get them. Derive every port the workspace's services need from it ($PORT or "
            + "$DRAKKAR_PORT_BASE for the app, $DRAKKAR_PORT_BASE + 1, + 2… for the others) and write them into "
            + "its env; never compute ports from $DRAKKAR_WORKSPACE_INDEX.\n"
            + "\nTeardown\n"
            + "- Teardown runs after Delete, also for the trial run, in the deleted folder moved to Drakkar's trash: "
            + "the same folder name at another path, so never rely on the "
            + "workspace's absolute path; use $DRAKKAR_WORKSPACE_KEY and the other variables.\n"
            + "- Teardown drops only data stores whose names contain $DRAKKAR_WORKSPACE_KEY, never the main one, and "
            + "stops only what setup started; it also removes what full setup made, whether or not it ran. It must "
            + "also work while the shared services are stopped: start them for the cleanup and leave them as they "
            + "were.\n"
            + "\nQuestions\n"
            + "- Do what the project makes obvious without asking. Ask the user only at real forks, all in one "
            + "message, each with the option you recommend: whether workspaces need the main checkout's real data "
            + "(then full_setup copies it), a separate stack when the shared one cannot be used, whether a "
            + "workspace runs background workers, and code or config changes to isolate workspaces (hardcoded "
            + "database or connection names, test config, cache prefixes, fixed ports): list the exact changes and "
            + "ask before editing application code.\n"
            + "\nRules\n"
            + "- Keep it as simple and fast as the project allows: only the steps this project needs, nothing for "
            + "tools or services it doesn't use; prefer what \"copy\" clones over reinstalling; avoid starting a "
            + "fresh container or process for every command.\n"
            + "- Take each value (database names, credentials, hosts, ports, URLs) from the project's own "
            + "configuration and write the workspace's own into it, whatever the stack: .env for Laravel, "
            + "package.json and .env for Node, application.yml or SERVER_PORT and SPRING_DATASOURCE_URL for Spring, "
            + "settings or pyproject.toml for Python. Never hardcode them in a script.\n"
            + "- Keep every command idempotent (safe to run twice).\n"
            + "\nCheck\n"
            + "- Once the user has allowed the saved commands and copy entries, call "
            + "\(WorkspaceSettingsMCPTools.tryWorkspaceSetup): "
            + "Drakkar makes a trial workspace, runs its setup and deletes it, which runs teardown. If it fails, fix "
            + "the settings and try again until it passes.\n"
            + "\nYour answer\n"
            + "- First what the user must do or watch out for: whether the main checkout's own tests can reach its "
            + "development database (no test database in the test config), busy ports, stopped services, other "
            + "risks. Then how the setup works, briefly, and how the trial run went."
    }

    /// One rule per agent setting a workspace keeps its own (``AgentProfile/defaultCopy``): it stays a copy
    /// line, as the synced folder that holds it never brings it.
    private static func ownSettingsRules(agents: AgentRegistry) -> String {
        agents.all.flatMap { profile in
            profile.defaultCopy.map { line in
                let folder = profile.files.roots.first { root in
                    profile.files.folders.contains(root) && WorkspaceCopyList.path(line, isIn: root)
                }
                let synced = folder.map { ", and a synced \($0)/ never brings it" } ?? ""
                return "- Keep \(line) in \"copy\" in the mode copy: each workspace keeps its own\(synced).\n"
            }
        }.joined()
    }

    /// The rules for the projects of a folder of several repositories, on top of ``rules(agents:)``.
    package static let folderRules =
        "Projects of a folder\n"
        + "- A workspace of the folder holds some of its projects, each a worktree in the folder of the same "
        + "name; $\(WorkspaceEnvironment.projects) lists them, one name per line in the folder's order. Each "
        + "project's setup, full setup and teardown run in its own folder.\n"
        + "- Set up each project as if it were alone, with its own settings. A project that uses no other is "
        + "done there.\n"
        + "- Infrastructure is shared, one per Mac, run from the main checkout: database servers, caches, queues. "
        + "A workspace gets only its own database or prefix on it; never start the same containers for each "
        + "workspace. A project that only runs that infrastructure (a docker-compose repository) gets no setup "
        + "and is not taken into workspaces.\n"
        + "- Whatever runs a project's code is the workspace's own: from its folder, on its ports (an app "
        + "container, a dev server, a bot).\n"
        + "- Connect projects only where they are connected in the main checkout: to a neighbour in "
        + "$\(WorkspaceEnvironment.projects), its copy in the workspace and its port; to one not in it, the one "
        + "the main checkout runs. Where the main checkout is unclear (a frontend that talks to a remote "
        + "backend), ask.\n"
        + "- Each project gets ten ports of its own: $\(WorkspaceEnvironment.port) and "
        + "$\(WorkspaceEnvironment.portBase) are its first. A neighbour's ten start at "
        + "$\(WorkspaceEnvironment.groupPortBase) + 10 * its place in the folder (workspace_settings lists the places).\n"
        + "- A project's folder in a workspace has the same name as in the main checkout, so never name "
        + "containers, compose projects (COMPOSE_PROJECT_NAME, which docker compose otherwise takes from the "
        + "folder) or volumes after the folder: take the names from $\(WorkspaceEnvironment.key).\n"
        + "- List the code changes each project needs to isolate workspaces (hardcoded container names, database "
        + "names, API addresses) and ask before making them."
}
