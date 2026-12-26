#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The flows as the Mac has them, which every host keeps a copy of: its checks, plugins and Always rules come from
/// the last copy the Mac sent, whether or not the Mac is there.
///
/// The Mac is the source: a host never changes its copy itself, an agent's change waits as a proposal for the Mac.
package struct FlowsCopy: Sendable, Hashable, Codable {
    /// Every flow, sorted by name.
    package var flows: [Flow]
    /// The lines that wait for the user's Allow, sorted: they do not run.
    package var awaiting: [FlowLineRef]
    /// The flow of a project that names none, `Settings.defaultFlow`; `nil` for none.
    package var defaultFlow: String?
    /// The slugs of the flows more than one project has as its own, sorted, which only the user changes; `nil` for
    /// none, and from a Mac that tells none.
    package var shared: [String]?
    /// The agents' changes of lines that work, sorted, waiting for the user's Allow; `nil` for none, and from a Mac
    /// that tells none.
    package var requests: [FlowRequest]?
    /// The copy's version: the SHA-256 of what it holds, the same for the same flows on every machine.
    package var version: String

    /// A copy of `flows`, its version made from them.
    ///
    /// - Parameters:
    ///   - flows: Every flow.
    ///   - awaiting: The lines that wait for the user's Allow.
    ///   - defaultFlow: The flow of a project that names none.
    ///   - shared: The flows more than one project has as its own.
    ///   - requests: The agents' changes that wait for the user's Allow; a line one adds is in `awaiting`.
    package init(
        flows: [Flow],
        awaiting: Set<FlowLineRef>,
        defaultFlow: String?,
        shared: Set<String> = [],
        requests: [FlowRequest] = []
    ) {
        self.flows = flows
        self.awaiting = awaiting.sorted { ($0.flow, $0.line) < ($1.flow, $1.line) }
        self.defaultFlow = defaultFlow
        self.shared = shared.isEmpty ? nil : shared.sorted()
        let changes = requests.filter { !$0.change.isAddition }
            .sorted { ($0.change.flow, $0.change.line) < ($1.change.flow, $1.change.line) }
        self.requests = changes.isEmpty ? nil : changes
        version = ""
        version = Self.version(of: self)
    }

    /// No flows: what a host has before the Mac sent any.
    package static let empty = FlowsCopy(flows: [], awaiting: [], defaultFlow: nil)

    /// The flow with `slug`.
    package func flow(_ slug: String) -> Flow? {
        flows.first { $0.slug == slug }
    }

    /// The flow of a project that names `assigned`: that flow, else the default flow, else `Default`, else the first;
    /// `nil` without flows.
    package func flow(assigned: String?) -> Flow? {
        assigned.flatMap(flow(_:)) ?? defaultFlow.flatMap(flow(_:)) ?? flow(Flow.firstSlug) ?? flows.first
    }

    /// The own flow of a project that names `assigned`, which adds its lines to the default flow; `nil` for a project
    /// with none, or one that names the default flow.
    package func ownFlow(assigned: String?) -> Flow? {
        guard let own = assigned.flatMap(flow(_:)), own.slug != flow(assigned: nil)?.slug else { return nil }
        return own
    }

    /// What an agent runs in a project that names `assigned`: the default flow with the project's own flow added to it
    /// (``Flow/adding(_:)``), every line that does not run now turned off; `nil` without flows.
    ///
    /// Its slug is the own flow's, else the default flow's: the projects of one flow share one plugin.
    package func running(assigned: String?) -> Flow? {
        guard let base = flow(assigned: nil) else { return nil }
        guard let own = ownFlow(assigned: assigned) else { return runnable(base) }
        return runnable(base).adding(runnable(own))
    }

    /// `flow` with every line that does not run now turned off: lines waiting for Allow, and lines that do nothing
    /// (``Flow/runnable``).
    package func runnable(_ flow: Flow) -> Flow {
        Self.runnable(flow, awaiting: Set(awaiting))
    }

    /// `flow` with every line that does not run now turned off: those of `awaiting`, and lines that do nothing.
    package static func runnable(_ flow: Flow, awaiting: Set<FlowLineRef>) -> Flow {
        var allowed = flow
        for index in allowed.lines.indices
        where awaiting.contains(FlowLineRef(flow: flow.slug, line: allowed.lines[index].id)) {
            allowed.lines[index].enabled = false
        }
        return allowed.runnable
    }

    /// The Always rules an agent gets in a project that names `assigned` (``running(assigned:)``), for a starting
    /// session of `agent` that takes `limit` characters; `nil` when no line of its runs there.
    package func rulesContext(assigned: String?, agent: AgentKind, limit: Int?) -> FlowRulesContext? {
        running(assigned: assigned).flatMap { FlowRulesContext(flow: $0, agent: agent, limit: limit) }
    }

    /// The SHA-256 of the copy's JSON without its version, keys sorted.
    private static func version(of copy: FlowsCopy) -> String {
        var unversioned = copy
        unversioned.version = ""
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        // Strings, numbers and data only: encoding cannot fail.
        return SHA256Digest.hex(of: (try? encoder.encode(unversioned)) ?? Data())
    }
}
