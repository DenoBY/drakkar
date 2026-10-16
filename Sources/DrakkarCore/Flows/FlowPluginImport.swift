import Foundation

/// A Claude Code plugin copied into Drakkar for flows to load.
package struct ImportedFlowPlugin: Sendable, Hashable, Identifiable {
    /// The `plugin` of its lines and the name of its link in a project's plugin folder.
    package var slug: String
    package var source: FlowPluginSource
    /// What its newest copy holds.
    package var contents: FlowPluginContents
    /// The key the user's Allow of its newest copy is kept under; `nil` when it runs nothing.
    package var allowKey: String?
    /// Whether the newest copy runs nothing or the user allowed it.
    package var isAllowed: Bool
    /// The copy projects load, the newest one the user allowed or that runs nothing.
    ///
    /// After an Update that waits for Allow it is still the one before; `nil` when no copy was ever
    /// allowed.
    package var loadedFolder: URL?

    package var id: String { slug }

    /// Whether Drakkar links a copy of it into projects.
    package var mayLoad: Bool { loadedFolder != nil }

    package init(
        slug: String,
        source: FlowPluginSource,
        contents: FlowPluginContents,
        allowKey: String?,
        isAllowed: Bool,
        loadedFolder: URL?
    ) {
        self.slug = slug
        self.source = source
        self.contents = contents
        self.allowKey = allowKey
        self.isAllowed = isAllowed
        self.loadedFolder = loadedFolder
    }
}

/// A plugin copied in but not added to a flow yet: what the import question shows.
package struct FlowPluginStage: Sendable, Hashable, Identifiable {
    /// Its hidden folder in `flow-plugins/imported/`.
    package var id: String
    /// The folder it goes to when committed.
    package var slug: String
    package var source: FlowPluginSource
    package var contents: FlowPluginContents
    /// The key an Allow of it is kept under; `nil` when it runs nothing.
    package var allowKey: String?

    package init(id: String, slug: String, source: FlowPluginSource, contents: FlowPluginContents, allowKey: String?) {
        self.id = id
        self.slug = slug
        self.source = source
        self.contents = contents
        self.allowKey = allowKey
    }
}
