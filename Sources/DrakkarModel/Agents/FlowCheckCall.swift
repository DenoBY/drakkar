#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What the URL of a flow line's hook names: `/flow?line=<id>&check=<fingerprint>&limit=<seconds>`.
package struct FlowCheckCall: Sendable, Hashable {
    /// The line's id.
    package var line: String
    /// The fingerprint of the line as the hook was written (`FlowLine.checkFingerprint`), `nil` when the URL has none.
    package var check: String?
    /// The line's whole budget as the hook names it, at most the longest a line can have; `nil` when the URL has none.
    package var limit: Duration?

    /// How much longer than its budget a check may take to answer: the command is stopped at the budget.
    package static let margin = Duration.seconds(5)

    package init(line: String, check: String?, limit: Duration?) {
        self.line = line
        self.check = check
        self.limit = limit
    }

    /// Reads the query of a request's URL, `nil` without a line.
    ///
    /// The `flow` that older hooks send is ignored: the project of the agent's pane decides the flow.
    package init?(uri: String) {
        let items = URLComponents(string: "http://localhost" + uri)?.queryItems ?? []
        let value = { (name: String) in items.first { $0.name == name }?.value.flatMap { $0.isEmpty ? nil : $0 } }
        guard let line = value("line") else { return nil }
        let longest = (FlowLine.maxTimeLimit + FlowLine.snapshotLimit).components.seconds
        self.init(
            line: line,
            check: value("check"),
            limit: value("limit").flatMap(Int64.init).map { .seconds(min(max($0, 1), longest)) }
        )
    }

    /// How long the check may take before its answer is empty: its budget, the default limit without one, and
    /// ``margin``.
    package var deadline: Duration {
        (limit ?? FlowLine.defaultTimeLimit) + Self.margin
    }
}
