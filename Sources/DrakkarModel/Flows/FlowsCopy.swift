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
    /// The imported plugins each flow links into its projects, by the flow's slug; `nil` when no flow links one.
    ///
    /// Their folders are the Mac's, as it allowed them: a host links only those it has itself.
    package var plugins: [String: [FlowPluginLink]]?
    /// The copy's version: the SHA-256 of what it holds, the same for the same flows on every machine.
    package var version: String

    /// A copy of `flows`, its version made from them.
    ///
    /// - Parameters:
    ///   - flows: Every flow.
    ///   - awaiting: The lines that wait for the user's Allow.
    ///   - defaultFlow: The flow of a project that names none.
    ///   - plugins: The imported plugins each flow links, by the flow's slug.
    package init(
        flows: [Flow],
        awaiting: Set<FlowLineRef>,
        defaultFlow: String?,
        plugins: [String: [FlowPluginLink]] = [:]
    ) {
        self.flows = flows
        self.awaiting = awaiting.sorted { ($0.flow, $0.line) < ($1.flow, $1.line) }
        self.defaultFlow = defaultFlow
        let linked = plugins.filter { !$0.value.isEmpty }
        self.plugins = linked.isEmpty ? nil : linked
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

    /// The imported plugins the flow `slug` links into its projects.
    package func pluginLinks(ofFlow slug: String) -> [FlowPluginLink] {
        plugins?[slug] ?? []
    }

    /// Line `id` of the flow `slug` when it may run now: it works and does not wait for Allow.
    package func runnableLine(_ id: String, inFlow slug: String) -> FlowLine? {
        guard let flow = flow(slug), let line = runnable(flow).line(id), line.enabled else { return nil }
        return line
    }

    /// The Always rules of the flow of a project that names `assigned`, for a starting session that takes `limit`
    /// characters; `nil` when the flow has no line that runs.
    package func rulesContext(assigned: String?, limit: Int) -> FlowRulesContext? {
        flow(assigned: assigned).flatMap { FlowRulesContext(flow: runnable($0), limit: limit) }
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
