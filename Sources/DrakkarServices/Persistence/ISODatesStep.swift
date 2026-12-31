import DrakkarLocalFiles
import DrakkarModel

enum ISODatesStep {
    static func upgraded(_ file: JSONValue) -> JSONValue? {
        let dated = file.datesToISO8601(
            at: "projects.*.lastOpened",
            "scratch.sessions.*.known.date",
            "trashedProjects.*.purgeAt",
            "trashedProjects.*.project.lastOpened",
            "trashedProjects.*.stays.lastOpened"
        )
        return ["windows.*.projects.*", "closedProjects.*"].reduce(dated) { state, layouts in
            state.changed(at: layouts, workspaces)
                .changed(at: "\(layouts).places.*", workspaces)
                .changed(at: "\(layouts).places.*", hostID)
        }
    }

    private static func workspaces(of layout: JSONValue) -> JSONValue {
        layout.changed(at: "workspaces.*.tabs.*.content", panes)
    }

    private static func panes(of content: JSONValue) -> JSONValue {
        content.datesToISO8601(at: "pane.lastActivity")
            .changed(at: "split.first", panes)
            .changed(at: "split.second", panes)
    }

    private static func hostID(of place: JSONValue) -> JSONValue {
        guard case .object(var fields) = place, let host = fields.removeValue(forKey: "hostId") else { return place }
        fields["hostID"] = host
        return .object(fields)
    }
}
