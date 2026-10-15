import AppKit
import DrakkarCore
import DrakkarState

/// Ask claude to set up: a new claude tab in the main checkout that starts with the request sent.
@MainActor
enum SetupAssistant {
    /// The request claude starts with.
    static let prompt =
        "Set up Drakkar workspaces for this project. Write \(WorkspaceConfig.relativePath) with \"setup\" "
        + "(make a fresh worktree ready to run: dependencies, .env from its example), \"teardown\" and \"copy\" "
        + "(untracked files to copy from the main checkout, gitignore patterns). "
        + "Reuse the services the main checkout already runs (docker containers, database server, Redis, queues); "
        + "do not start a second copy of the stack unless the project cannot share it. "
        + "Give each workspace its own database and test database on the shared server, named from "
        + "$DRAKKAR_WORKSPACE_KEY (e.g. <app>_$DRAKKAR_WORKSPACE_KEY and <app>_test_$DRAKKAR_WORKSPACE_KEY); "
        + "set them in the workspace's .env, create them and run migrations in setup. "
        + "Teardown drops only databases whose names contain $DRAKKAR_WORKSPACE_KEY, never the main one, "
        + "and stops only what setup started. "
        + "If a dev server must run in several workspaces at once, use port <default> + $DRAKKAR_WORKSPACE_INDEX. "
        + "Keep every command idempotent (safe to run twice). "
        + "If the project needs code or config changes to isolate workspaces (hardcoded database/connection names, "
        + "test config such as phpunit.xml, Redis flushes or prefixes, fixed ports), list the exact changes and ask "
        + "before editing application code. Put helper scripts in .drakkar/."

    /// Opens the tab; it takes focus like any new tab.
    static func ask(in project: ProjectStore) {
        project.startSetupAssistant(prompt: prompt)
    }
}
