import DrakkarModel

final class WorkedWorktrees {
    private struct Look {
        var from: Set<AgentWorkFolders>?
    }

    private var looks: [String: Look] = [:]

    func moved(in project: String, from before: Set<AgentWorkFolders>) -> Bool {
        let isLooking = looks[project] != nil
        if looks[project]?.from == nil { looks[project] = Look(from: before) }
        return !isLooking
    }

    func next(in project: String) -> Set<AgentWorkFolders>? {
        guard let from = looks[project]?.from else {
            looks[project] = nil
            return nil
        }
        looks[project] = Look(from: nil)
        return from
    }
}
