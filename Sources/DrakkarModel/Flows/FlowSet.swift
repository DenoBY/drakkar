#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Lines of a flow that belong together and are turned on and off together, kept in `flow.json`.
///
/// A line joins a set with `set: <id>` in its header; a "when the role finishes" line has no `set`
/// of its own and is in the set of its role.
package struct FlowSet: Sendable, Hashable, Identifiable, Codable {
    /// A ``FlowSlug`` lines name the set by; renaming the set keeps it.
    package var id: String
    package var name: String
    /// What the set is for, in one or two sentences; empty for none.
    package var about: String
    /// A set turned off keeps every line in it from doing anything, whatever the line's own switch says.
    package var enabled: Bool

    package init(id: String, name: String, about: String = "", enabled: Bool = true) {
        self.id = id
        self.name = name
        self.about = about
        self.enabled = enabled
    }
}
