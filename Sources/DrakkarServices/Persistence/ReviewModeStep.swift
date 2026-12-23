import DrakkarModel

/// The step of `state.json` from 5 to 6: the Review mode opens as the Changes panel of Workspaces with its file in the
/// preview tab, and the tabs of commits' files go in the one list of diffs.
enum ReviewModeStep {
    static func upgraded(_ file: JSONValue) -> JSONValue? {
        guard case .object(var state) = file else { return file }
        state["closedProjects"] = state["closedProjects"].map { each($0, project) }
        state["windows"] = state["windows"].map { windows in
            each(windows) { window in
                guard case .object(var fields) = window else { return window }
                fields["projects"] = fields["projects"].map { each($0, project) }
                return .object(fields)
            }
        }
        return .object(state)
    }

    private static func each(_ list: JSONValue, _ change: (JSONValue) -> JSONValue) -> JSONValue {
        guard case .array(let items) = list else { return list }
        return .array(items.map(change))
    }

    private static func project(_ layout: JSONValue) -> JSONValue {
        guard case .object(var fields) = withDiffs(layout) else { return layout }
        fields["places"] = fields["places"].map { each($0, withDiffs) }
        guard case .object(var review)? = fields["review"] else {
            if fields["mode"] == .string("review") { openChanges(&fields) }
            return .object(fields)
        }
        let path = review.removeValue(forKey: "file")
        fields["review"] = .object(review)
        guard fields["mode"] == .string("review") else { return .object(fields) }
        openChanges(&fields)
        guard case .string? = path, case .string? = review["target"] else { return .object(fields) }
        var diffs: [JSONValue] = []
        if case .array(let commits)? = fields["diffs"] { diffs = commits }
        fields["selectedDiff"] = .number(Double(diffs.count))
        let shown = ["copy": review["target"], "path": path, "openedFrom": review["target"], "preview": .bool(true)]
        fields["diffs"] = .array(diffs + [.object(shown.compactMapValues(\.self))])
        return .object(fields)
    }

    private static func openChanges(_ fields: inout [String: JSONValue]) {
        fields["mode"] = .string("workspaces")
        fields["rightPanels"] = .array([.string("changes")])
    }

    private static func withDiffs(_ layout: JSONValue) -> JSONValue {
        guard case .object(var fields) = layout else { return layout }
        if let commits = fields.removeValue(forKey: "commitDiffs") {
            fields["diffs"] = each(commits) { .object(["commit": $0]) }
        }
        if let selected = fields.removeValue(forKey: "selectedCommitDiff") { fields["selectedDiff"] = selected }
        return .object(fields)
    }
}
