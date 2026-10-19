import AppKit
import DrakkarCore
import DrakkarState
import Foundation

/// Ask claude to set up: a new claude tab in the main checkout that starts with the request sent.
@MainActor
enum SetupAssistant {
    /// The request claude starts with, ending with the settings the project has now.
    ///
    /// - Parameter current: The project's workspace settings as Workspace settings show them.
    /// - Returns: The request.
    static func prompt(current: WorkspaceSettingsSnapshot) -> String {
        request + " Current settings: " + settingsJSON(current)
    }

    private static let request =
        "Set up Drakkar workspaces for this project. Save them with Drakkar's "
        + "\(WorkspaceSettingsMCPTools.saveWorkspaceSettings) tool, not by writing a file: \"setup\" "
        + "(make a fresh worktree ready to run: dependencies, the workspace's own values in .env), \"teardown\" and \"copy\" "
        + "(untracked files to copy from the main checkout, gitignore patterns). "
        + "Put dependency folders such as vendor/ and node_modules/ in \"copy\": they are cloned in seconds, "
        + "and agent copies (the folders subagents work in) get \"copy\" but never run setup. "
        + "Setup may still run the install to catch up with the lock file. "
        + "Put the main checkout's untracked env files (.env and the like) in \"copy\", even when the current "
        + "settings lack them: they hold the working configuration and local keys that the example lacks or has out of date. "
        + "Setup then rewrites only "
        + "the workspace's own values in them (database, Redis prefix, ports, URLs); it starts from the example only "
        + "when the main checkout has no .env. "
        + "Keep .claude/settings.local.json in \"copy\": Drakkar brings CLAUDE.md and .claude/ itself, "
        + "but not this file. "
        + "Reuse the services the main checkout already runs (docker containers, database server, Redis, queues); "
        + "do not start a second copy of the stack unless the project cannot share it. "
        + "Give each workspace its own database and test database on the shared server, named from "
        + "$DRAKKAR_WORKSPACE_KEY (e.g. <app>_$DRAKKAR_WORKSPACE_KEY and <app>_test_$DRAKKAR_WORKSPACE_KEY); "
        + "set them in the workspace's .env, create them and run migrations in setup. "
        + "Teardown drops only databases whose names contain $DRAKKAR_WORKSPACE_KEY, never the main one, "
        + "and stops only what setup started. "
        + "Each workspace has its own block of $DRAKKAR_PORT_COUNT (10) free ports starting at $DRAKKAR_PORT_BASE "
        + "($PORT is the same first port); setup, teardown and every terminal of the workspace get them. "
        + "Derive every port the workspace's services need from it ($PORT or $DRAKKAR_PORT_BASE for the app, "
        + "$DRAKKAR_PORT_BASE + 1, + 2… for the database, Redis, Vite) and write them into its .env; "
        + "never compute ports from $DRAKKAR_WORKSPACE_INDEX. "
        + "In a workspace linked with other repositories, setup and the terminals also get "
        + "$DRAKKAR_LINKED_<PROJECT> (the path of that repository's copy); teardown runs after the link is gone "
        + "and does not, so it cleans up with this workspace's own variables only. "
        + "Keep every command idempotent (safe to run twice). "
        + "Keep it as simple and fast as the project allows: only the steps this project needs, nothing for tools "
        + "or services it doesn't use; prefer what \"copy\" clones over reinstalling; avoid starting a fresh "
        + "container or process for every command; if copying the main checkout's data is faster than building it "
        + "from scratch, offer that. "
        + "A server or worker that setup starts must come back after the Mac or Docker restarts "
        + "(e.g. docker run --restart unless-stopped); otherwise say which command starts it again. "
        + "Teardown must also work while the shared services are stopped: start them for the cleanup "
        + "and leave them as they were. "
        + "Check whether the main checkout's own tests can reach its development database "
        + "(e.g. phpunit.xml or the test config sets no test database); if they can, say so first in your answer. "
        + "If the project needs code or config changes to isolate workspaces (hardcoded database/connection names, "
        + "test config such as phpunit.xml, Redis flushes or prefixes, fixed ports), list the exact changes and ask "
        + "before editing application code. Put helper scripts in .drakkar/ and leave it out of \"copy\": "
        + "Drakkar decides whether git sees it and brings it into every workspace and agent copy. "
        + "Never edit .git/info/exclude. "
        + "In your answer put first what the user must do or watch out for (busy ports, stopped services, "
        + "risks), then how the setup works."

    /// `{"copy":[".env*"],"setup":null,"teardown":null}`: the arguments the tool takes, as they are now.
    private static func settingsJSON(_ current: WorkspaceSettingsSnapshot) -> String {
        let settings: [String: Any] = [
            "setup": current.setup ?? NSNull(),
            "teardown": current.teardown ?? NSNull(),
            "copy": current.copy,
        ]
        let data = try? JSONSerialization.data(
            withJSONObject: settings,
            options: [.sortedKeys, .withoutEscapingSlashes]
        )
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    /// Opens the tab; it takes focus like any new tab.
    static func ask(in project: ProjectStore) {
        project.startSetupAssistant(prompt: prompt(current: project.workspaceSettings()))
    }
}
