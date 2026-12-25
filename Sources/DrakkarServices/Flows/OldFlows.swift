import DrakkarModel
import Foundation

/// Takes over flows of an older format on disk.
///
/// The agent they were written for supplies it.
package protocol OldFlows: Sendable {
    /// Whether `folder` holds a flow of the older format.
    func isOld(_ folder: URL) -> Bool

    /// Reads the flow in `folder` as it is in today's format; nothing is written.
    ///
    /// - Parameters:
    ///   - folder: The flow's folder.
    ///   - unanswered: The ids of the lines an agent added that the user has not answered yet: they come over off.
    /// - Returns: The flow in today's format.
    /// - Throws: ``OldFlowsFailure`` when the folder has to be fixed first.
    func takeOver(_ folder: URL, unanswered: Set<String>) throws(OldFlowsFailure) -> TakenOverFlow

    /// An earlier text of the old line `id` as the files of the line it became, at `place`; `nil` when it does not read.
    func version(_ text: String, of id: String, at place: FlowPlace) -> FlowLine?
}

/// Why a flow of an older format stays as it is.
package struct OldFlowsFailure: Error, Sendable, Hashable {
    package var reason: String

    package init(reason: String) {
        self.reason = reason
    }
}

/// A flow of an older format in today's.
package struct TakenOverFlow: Sendable {
    package var name: String
    package var lines: [FlowLine] = []
    package var groups: [FlowGroup]
    /// The keys of the old `flow.json` Drakkar does not know.
    package var otherFields: [String: JSONValue] = [:]
    /// The folders a line's folder was a link to, by the line's id: the new one links there too, and nothing in it is
    /// written.
    package var links: [String: URL] = [:]
    /// The id each line had, by the id it has now.
    package var origins: [String: String] = [:]
    /// The user's own files and folders at the root of the old folder, which come along as they are.
    package var others: [URL]

    package init(name: String, groups: [FlowGroup], others: [URL]) {
        self.name = name
        self.groups = groups
        self.others = others
    }

    /// Its `flow.json`.
    package var manifest: FlowManifest {
        var manifest = FlowManifest(name: name, items: lines.map(FlowManifest.Item.init), groups: groups)
        manifest.otherFields = otherFields
        return manifest
    }
}
