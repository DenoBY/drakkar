import DrakkarModel
import Foundation

/// A project for ``FlowPlugins/sync(flows:projects:)``: its folder should point at `flow`.
package struct FlowPluginProject: Sendable, Hashable {
    /// The project's root folder.
    package var root: URL
    /// Slug of the flow the agent follows there; `nil` when there is none, which empties its folder.
    package var flow: String?
    /// Imported plugins the flow loads besides its own, allowed and without a clash of names.
    package var plugins: [FlowPluginLink]

    package init(root: URL, flow: String?, plugins: [FlowPluginLink] = []) {
        self.root = root
        self.flow = flow
        self.plugins = plugins
    }
}

/// An imported plugin linked into a project's plugin folder next to the flow's own.
package struct FlowPluginLink: Sendable, Hashable {
    /// The link's name in the project's folder.
    package var name: String
    /// The plugin's folder.
    package var folder: URL

    package init(name: String, folder: URL) {
        self.name = name
        self.folder = folder
    }
}

/// The flows built into the agent's plugins, and the folder each project loads them from.
package protocol FlowPlugins: Sendable {
    /// Returns the folder the agent loads the flow's plugins from in the project at `root`.
    ///
    /// - Parameter root: The project's root, symlinks resolved, so one project always has one folder.
    /// - Returns: The folder, which may not exist yet.
    nonisolated func projectFolder(forProject root: URL) -> URL

    /// Builds every flow, drops the plugins of flows that are gone and points each project at its flow.
    ///
    /// A project whose flow is `nil`, missing or could not be built loses its folder, so nothing
    /// passes a folder with no plugin in it.
    ///
    /// - Parameters:
    ///   - flows: Every flow.
    ///   - projects: The projects to link.
    /// - Returns: The roots of the projects whose folder now points at their flow.
    func sync(flows: [Flow], projects: [FlowPluginProject]) async -> Set<URL>

    /// Sets the hook server the flows' checks post to, for the builds that follow.
    ///
    /// The port changes on every launch, so plugins built before this have no checks; sync again after it.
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
