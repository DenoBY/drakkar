import DrakkarModel

/// Codex keeps the permissions of a session with it, and a resumed one goes on with those, whatever its server was
/// told: the tab asks for its own.
struct CodexTabRights: Hashable, Sendable {
    let sandbox: String?
    let approval: String?
    let reviewer: String?

    init?(options: [String]) {
        func value(of key: String) -> String? {
            options.last { $0.hasPrefix("\(key)=") }.map {
                $0.dropFirst(key.count + 1).trimming(ScalarSet(charactersIn: "\"'"))
            }
        }
        sandbox = value(of: "sandbox_mode")
        approval = value(of: "approval_policy")
        reviewer = value(of: "approvals_reviewer")
        if sandbox == nil, approval == nil { return nil }
    }

    func settings(ofThread id: String) -> JSONValue {
        var settings: [String: JSONValue] = ["threadId": .string(id)]
        if let approval { settings["approvalPolicy"] = .string(approval) }
        if let reviewer { settings["approvalsReviewer"] = .string(reviewer) }
        settings["sandboxPolicy"] = sandbox.flatMap(Self.policy)
        return .object(settings)
    }

    private static func policy(of sandbox: String) -> JSONValue? {
        switch sandbox {
        case "read-only": ["type": "readOnly", "networkAccess": false]
        case "workspace-write":
            [
                "type": "workspaceWrite", "writableRoots": [], "networkAccess": false, "excludeTmpdirEnvVar": false,
                "excludeSlashTmp": false,
            ]
        case "danger-full-access": ["type": "dangerFullAccess"]
        default: nil
        }
    }
}
