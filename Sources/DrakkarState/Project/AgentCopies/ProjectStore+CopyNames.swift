import DrakkarModel
import Foundation

extension ProjectStore {
    package func name(of copy: WorkspaceModel) -> String {
        if copy.isMain { return mainName }
        guard copy.ownerName != nil else { return copy.name }
        return agents.copyRowName(branch: copy.branch, madeOn: copy.record.branch, folder: copy.folderName)
    }

    package func shortName(of copy: WorkspaceModel) -> String {
        let name = name(of: copy)
        guard copy.ownerName != nil else { return name }
        return agents.subagentCopyNames.shortName(name, folder: copy.folderName)
    }
}

extension [SubagentCopyNames] {
    package func shortName(_ name: String, folder: String) -> String {
        name == folder ? agentID(name: name) ?? name : name
    }
}
