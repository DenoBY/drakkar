import DrakkarLocalFiles
import DrakkarModel
import Foundation

extension FileFlowStore {
    static let requestsFileName = "flow-requests.json"

    var requestsFile: AgentRequestsFile<FlowLineChange> {
        AgentRequestsFile(url: folder.file(Self.requestsFileName), log: Self.log)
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
                try saveLine(line, in: change.flow, approvedByUser: false, changedBy: .agent(request.author.agent))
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
            try saveLine(proposed, in: change.flow, approvedByUser: worked, changedBy: author)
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
