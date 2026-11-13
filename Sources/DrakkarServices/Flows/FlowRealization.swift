import DrakkarModel
import Foundation

/// The agent's flow plugins on this Mac, which this Mac's host builds from its copy of the flows and links into
/// each project's folder (`flows.plugins`): where each project's folder is, and the hook server their checks post to.
package protocol FlowPlugins: Sendable {
    /// Returns the folder the agent loads the flow's plugins from in the project at `root`, as this Mac's host names
    /// it: the same path whatever the flow, so a shell can be given it before the host linked it.
    ///
    /// - Parameter root: The project's root, symlinks resolved, so one project always has one folder.
    /// - Returns: The folder, which may not exist yet.
    nonisolated func projectFolder(forProject root: URL) -> URL

    /// Gives this Mac's host the hook server the flows' checks post to, and returns once it rebuilt the plugins.
    ///
    /// The port changes on every launch, so plugins built before this have no checks.
    func useHookEndpoint(_ endpoint: HookEndpoint) async
}

/// The plugins imported into flows, the agents and skills of the agent's home folder, and Export.
package protocol FlowPluginImports: Sendable {
    /// Every imported plugin, read from disk; one whose copy can't be read says why.
    func imported() async -> ImportedFlowPlugins

    /// Copies the plugin in `folder` to a hidden staging folder and reads what it holds.
    ///
    /// - Throws: `FlowPluginError`.
    func stage(folder: URL) async throws(FlowPluginError) -> FlowPluginStage

    /// Clones the plugin at `input` (a URL or `owner/repo`) to a hidden staging folder.
    ///
    /// - Throws: `FlowPluginError`.
    func stage(git input: String) async throws(FlowPluginError) -> FlowPluginStage

    /// Clones the imported plugin `slug` again from its repository.
    ///
    /// - Throws: `FlowPluginError.notFromGit` for a plugin from a folder.
    func stageUpdate(of slug: String) async throws(FlowPluginError) -> FlowPluginStage

    /// Keeps a staged plugin as the plugin's newest copy, next to the copy projects load.
    ///
    /// - Parameters:
    ///   - stage: The staged plugin as it was shown.
    ///   - allowing: The user's Allow of what it runs, as shown.
    /// - Returns: The plugin; without Allow, a copy that runs something waits for it (projects keep
    ///   loading the copy allowed before), unless the user allowed exactly this before.
    /// - Throws: `FlowPluginError`; `changedSince` when the staged files no longer match.
    func commit(_ stage: FlowPluginStage, allowing: Bool) async throws(FlowPluginError) -> ImportedFlowPlugin

    /// Deletes a staged plugin.
    func discard(_ stage: FlowPluginStage) async

    /// Copies the imported plugin `slug` again, with what its links out lead to copied in, for the
    /// Allow question to show; nothing changes until the stage is committed.
    ///
    /// - Throws: `FlowPluginError`.
    func stageCopy(of slug: String) async throws(FlowPluginError) -> FlowPluginStage

    /// Allows what the imported plugin `slug` runs, if it still runs what `shownKey` stands for.
    ///
    /// - Throws: `FlowPluginError.changedSince`, `notImported`, `writeFailed`.
    func allow(_ slug: String, as shownKey: String) async throws(FlowPluginError)

    /// Deletes the imported plugin `slug`.
    func remove(_ slug: String) async

    /// The agents, skills and commands of the agent's home folder, read only.
    func homeItems() async -> [AgentHomeItem]

    /// What the plugin copy `folder` holds, `nil` when it can't be read.
    func contents(ofCopy folder: URL) async -> FlowPluginContents?

    /// The file a skill, agent or the hooks of the plugin copy `folder` come from, `nil` when it is
    /// not found.
    ///
    /// - Parameters:
    ///   - part: What the file holds.
    ///   - name: The skill's or agent's name as the agent knows it; ignored for hooks.
    ///   - folder: The plugin's copy.
    /// - Returns: The file's path inside the copy and its bytes.
    func file(of part: FlowPluginPart, named name: String, in folder: URL) async -> FlowPluginFile?

    /// Writes `flow` as a standalone plugin of the agent into the new folder `folder`.
    ///
    /// - Parameters:
    ///   - flow: The flow, or the part of it a set exports as (``Flow/part(ofSet:)``),
    ///     lines waiting for Allow already off; its slug names the plugin.
    ///   - imported: The imported plugins, named in its README.
    ///   - label: The plugin's description and origin.
    ///   - folder: A folder that does not exist yet.
    /// - Throws: `FlowPluginError.exportExists`, `writeFailed`.
    func export(_ flow: Flow, imported: [ImportedFlowPlugin], label: FlowExportLabel, to folder: URL)
        async throws(FlowPluginError)
}

/// What a file of an imported plugin holds, for ``FlowPluginImports/file(of:named:in:)``.
package enum FlowPluginPart: Sendable, Hashable {
    case skill, agent, hooks
}

/// A file of an imported plugin's copy.
package struct FlowPluginFile: Sendable, Hashable {
    /// Its path inside the copy, such as `skills/commits/SKILL.md`.
    package var path: String
    package var data: Data

    package init(path: String, data: Data) {
        self.path = path
        self.data = data
    }
}

/// What an exported plugin says about itself: its description and, in its README, what it was
/// made from.
package struct FlowExportLabel: Sendable, Hashable {
    /// The plugin's description in its manifest.
    package var description: String
    /// What the plugin was made from, such as `the Drakkar flow “Default”`.
    package var origin: String

    package init(description: String, origin: String) {
        self.description = description
        self.origin = origin
    }

    /// The label of a whole flow.
    package static func flow(_ flow: Flow) -> FlowExportLabel {
        FlowExportLabel(
            description: "Rules, skills, roles and checks of the flow \u{201C}\(flow.name)\u{201D}.",
            origin: "the Drakkar flow \u{201C}\(flow.name)\u{201D}"
        )
    }

    /// The label of `set` of `flow`: the set's About, or its name without one.
    package static func set(_ set: FlowSet, of flow: Flow) -> FlowExportLabel {
        let about = set.about.trimmingCharacters(in: .whitespacesAndNewlines)
        return FlowExportLabel(
            description: about.isEmpty
                ? "Rules, skills, roles and checks of the set \u{201C}\(set.name)\u{201D}." : about,
            origin: "the set \u{201C}\(set.name)\u{201D} of the Drakkar flow \u{201C}\(flow.name)\u{201D}"
        )
    }
}
