import DrakkarModel

/// The step of `state.json` from 6 to 7: the one session the Scratch window continued becomes its only tab.
enum ScratchTabsStep {
    /// What stood for the Scratch window in the banners of the Drakkars that write 6: such a banner opens the tab.
    private static let tab = "5C7A1E90-3BD4-4F62-9A11-C82E704DB635"

    static func upgraded(_ file: JSONValue) -> JSONValue? {
        guard case .object(var state) = file, case .object(var scratch)? = state["scratch"] else { return file }
        let session = scratch.removeValue(forKey: "currentSession")
        scratch["tabs"] = .array([])
        if let session, let record = record(of: session, in: scratch["sessions"]) {
            var fields: [String: JSONValue] = ["id": .string(tab), "kind": .string("agent"), "session": session]
            fields["folder"] = record["folder"]
            fields["machine"] = record["machine"]
            if case .object(let known)? = record["known"] { fields["sessionTitle"] = known["title"] }
            scratch["tabs"] = .array([.object(fields)])
            scratch["activeTab"] = .string(tab)
        }
        state["scratch"] = .object(scratch)
        return .object(state)
    }

    private static func record(of session: JSONValue, in sessions: JSONValue?) -> [String: JSONValue]? {
        guard case .array(let items)? = sessions else { return nil }
        return items.lazy.compactMap { item -> [String: JSONValue]? in
            guard case .object(let fields) = item, fields["id"] == session else { return nil }
            return fields
        }.first
    }
}
