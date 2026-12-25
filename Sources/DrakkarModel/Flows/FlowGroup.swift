#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Lines of a flow that belong together and are turned on and off together, kept in `flow.json`.
package struct FlowGroup: Sendable, Hashable, Identifiable, Codable {
    /// A ``FlowSlug`` lines name the group by; renaming the group keeps it.
    package var id: String
    package var name: String
    /// What the group is for, in one or two sentences; empty for none.
    package var about: String
    /// A group turned off keeps every line in it from doing anything, whatever the line's own switch says.
    package var enabled: Bool

    package init(id: String, name: String, about: String = "", enabled: Bool = true) {
        self.id = id
        self.name = name
        self.about = about
        self.enabled = enabled
    }
}
