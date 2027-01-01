import DrakkarLocalFiles
import DrakkarModel
import Foundation

extension FileFlowStore {
    static let requestsFileName = "flow-requests.json"

    var requestsFile: AgentRequestsFile<FlowLineChange> {
        AgentRequestsFile(url: folder.file(Self.requestsFileName), log: Self.log, versions: RequestsVersions.self)
    }

    private enum RequestsVersions: Int, DataFileVersions {
        case v1 = 1
        case v2

        static let kind = DataFileKind.userData
        static let readsOldCopies = true

        /// Drops the requests: a change of a line of the format before says nothing of today's line.
        ///
        /// The agent has to ask again. What it added is in the flow, off (``unansweredOldLines(of:)``).
        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: ["requests": []]
            case .v2: nil
            }
        }
    }

    /// The ids of the lines agents added to `flow` in the format before, which the user had not answered: that file, or
    /// the copy kept as it was first written over, names them.
    func unansweredOldLines(of flow: String) -> Set<String> {
        let files = [requestsFile.url, folder.file("flow-requests.v1.json")]
        for file in files {
            guard let data = try? Data(contentsOf: file),
                let fields = (try? JSONDecoder().decode(JSONValue.self, from: data))?.objectValue,
                fields["version"]?.intValue == 1
            else { continue }
            let added = fields["requests"]?.arrayValue?.compactMap { request -> String? in
                guard let change = request["change"], change["flow"]?.stringValue == flow, change["kind"]?["add"] != nil
                else { return nil }
                return change["line"]?.stringValue
            }
            return Set(added ?? [])
        }
        return []
    }

    func loadedRequests() -> AgentRequests<FlowLineChange> {
        if let requests { return requests }
        let read = requestsFile.read()
        requests = read
        return read
    }

    package func ask(_ request: FlowRequest) throws(FlowStoreError) {
        let change = request.change
        if case .add(let line) = change.kind {
            let replaced = loadedRequests()[change.subject]
            // Before the line is there, so it never works meanwhile.
            try changeRequests { $0.put(request) }
            do {
                let waiting = try existingFlow(change.flow).line(change.line)
                let author = FlowChange.agent(request.author.agent)
                try save(line, over: waiting, in: change.flow, allowing: nil, changedBy: author)
            } catch {
                let mustStayOff = (try? existingFlow(change.flow))?.line(change.line) != nil
                if let replaced {
                    try? changeRequests { $0.put(replaced) }
                } else if !mustStayOff {
                    try? changeRequests { $0.drop { $0 == request } }
                }
                refresh()
                throw error
            }
            return
        }
        guard try existingFlow(change.flow).line(change.line) != nil else {
            throw .noSuchLine(flow: change.flow, line: change.line)
        }
        try changeRequests { $0.put(request) }
        refresh()
    }

    package func allowRequest(_ shown: FlowRequest, over line: FlowLine) throws(FlowStoreError) {
        let change = shown.change
        guard let current = try existingFlow(change.flow).line(change.line) else {
            throw .noSuchLine(flow: change.flow, line: change.line)
        }
        guard current == line, loadedRequests().holds(shown) else {
            throw .changedSince(flow: change.flow, line: change.line)
        }
        switch change.kind {
        case .add:
            try approveLine(change.line, in: change.flow, as: line)
        case .save:
            guard let proposed = change.proposed(over: current) else { return }
            // What waited for another reason, such as an edit outside Drakkar, is not in what the user was shown.
            let worked = loadedApprovals().isApproved(current, inFlow: change.flow, loading: loading)
            let author = FlowChange.agent(shown.author.agent)
            try save(
                proposed,
                over: current,
                in: change.flow,
                allowing: worked ? proposed : nil,
                changedBy: author
            )
            try changeRequests { $0.drop { $0 == shown } }
            refresh()
        case .delete:
            try deleteLine(change.line, in: change.flow)
        }
    }

    package func declineRequest(_ shown: FlowRequest) throws(FlowStoreError) {
        let change = shown.change
        guard loadedRequests().holds(shown) else { throw .changedSince(flow: change.flow, line: change.line) }
        if change.isAddition, try existingFlow(change.flow).line(change.line) != nil {
            try deleteLine(change.line, in: change.flow)
        } else {
            try changeRequests { $0.drop { $0 == shown } }
            refresh()
        }
    }

    func changeRequests(_ change: (inout AgentRequests<FlowLineChange>) -> Void) throws(FlowStoreError) {
        var updated = loadedRequests()
        change(&updated)
        guard updated != loadedRequests() else { return }
        do throws(VersionedFileError) {
            try requestsFile.write(updated)
        } catch {
            throw .writeFailed(path: requestsFile.url.path(percentEncoded: false), reason: ErrorText.of(error))
        }
        requests = updated
    }

    func isAddition(_ id: String, in flow: String) -> Bool {
        loadedRequests()[FlowLineRef(flow: flow, line: id)]?.change.isAddition == true
    }
}
