#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// An agent's plugin copied into Drakkar for flows to load.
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
    /// The newest copy, the one ``contents`` was read from; `nil` when not known.
    package var currentFolder: URL?

    package var id: String { slug }

    /// Whether Drakkar links a copy of it into projects.
    package var mayLoad: Bool { loadedFolder != nil }

    package init(
        slug: String,
        source: FlowPluginSource,
        contents: FlowPluginContents,
        allowKey: String?,
        isAllowed: Bool,
        loadedFolder: URL?,
        currentFolder: URL? = nil
    ) {
        self.slug = slug
        self.source = source
        self.contents = contents
        self.allowKey = allowKey
        self.isAllowed = isAllowed
        self.loadedFolder = loadedFolder
        self.currentFolder = currentFolder
    }
}

/// A plugin imported on this Mac whose newest copy can't be read, so nothing of it loads.
package struct UnreadableFlowPlugin: Sendable, Hashable, Identifiable {
    package var slug: String
    package var source: FlowPluginSource
    package var problem: Problem

    package var id: String { slug }

    /// Why its copy can't be read.
    package enum Problem: Sendable, Hashable {
        /// The copy's folder is gone, by its path as shown: ``FlowPluginSource/shown(_:home:)``.
        case copyMissing(String)
        /// Its manifest is missing or not a plugin's: `noManifest` or `badManifest`.
        case manifest(FlowPluginError)
    }

    package init(slug: String, source: FlowPluginSource, problem: Problem) {
        self.slug = slug
        self.source = source
        self.problem = problem
    }

    /// Returns the full error, for the tooltip of its line, in the words of `dialect`, the agent's whose plugin it
    /// is.
    package func message(dialect: any FlowDialect) -> String {
        switch problem {
        case .copyMissing(let path): "Its copy \(path) is missing."
        // The import question's text speaks of "that folder", which a plugin line has none of.
        case .manifest(.noManifest): "Its copy has no \(dialect.pluginManifest)."
        case .manifest(let error): error.message(dialect: dialect)
        }
    }
}

/// Every plugin imported on this Mac: the ones that read, and the ones whose copy can't be read.
package struct ImportedFlowPlugins: Sendable, Hashable {
    package var readable: [ImportedFlowPlugin]
    package var unreadable: [UnreadableFlowPlugin]

    package init(readable: [ImportedFlowPlugin] = [], unreadable: [UnreadableFlowPlugin] = []) {
        self.readable = readable
        self.unreadable = unreadable
    }
}

/// A plugin copied in but not added to a flow yet: what the import question shows.
package struct FlowPluginStage: Sendable, Hashable, Identifiable {
    /// Its hidden folder among the agent's imported plugins.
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
