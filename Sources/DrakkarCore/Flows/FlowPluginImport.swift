import Foundation

/// A Claude Code plugin copied into Drakkar for flows to load.
package struct ImportedFlowPlugin: Sendable, Hashable, Identifiable {
    /// Its folder in `flow-plugins/imported/`, the `plugin` of its lines and the name of its link in
    /// a project's plugin folder.
    package var slug: String
    package var source: FlowPluginSource
    package var contents: FlowPluginContents
    /// The key the user's Allow of what it runs is kept under; `nil` when it runs nothing.
    package var allowKey: String?
    /// Whether the user allowed what it runs now.
    package var isAllowed: Bool

    package var id: String { slug }

    /// Whether Drakkar may link it into projects: it runs nothing, or the user allowed what it runs now.
    package var mayLoad: Bool { allowKey == nil || isAllowed }

    package init(
        slug: String,
        source: FlowPluginSource,
        contents: FlowPluginContents,
        allowKey: String?,
        isAllowed: Bool
    ) {
        self.slug = slug
        self.source = source
        self.contents = contents
        self.allowKey = allowKey
        self.isAllowed = isAllowed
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
