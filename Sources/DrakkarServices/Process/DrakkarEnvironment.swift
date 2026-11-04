/// Environment variables Drakkar sets in the processes it starts, whatever agent runs there.
package enum DrakkarEnvironment {
    /// Secret of the running Drakkar; requests without it are refused, and processes that carry it
    /// were started by this Drakkar.
    package static let token = "DRAKKAR_TOKEN"
    /// Id of the agent's pane; comes back in hook requests so events reach the right tab.
    package static let agentID = "DRAKKAR_AGENT_ID"
    /// URL of the hook server the agent's hooks post to.
    package static let hookURL = "DRAKKAR_HOOK_URL"
    /// Set while a status line proxy runs the user's own command, so a user's line that is the proxy
    /// cannot call itself.
    package static let statusLineNested = "DRAKKAR_STATUS_LINE_NESTED"
    /// A data folder other than the user's, for runs that must not touch the real settings and saved windows.
    package static let supportFolder = "DRAKKAR_SUPPORT_DIR"
    /// Id of the automation run a process belongs to, which finds what a crashed run left behind.
    package static let automationRun = "DRAKKAR_AUTOMATION_RUN"
}
