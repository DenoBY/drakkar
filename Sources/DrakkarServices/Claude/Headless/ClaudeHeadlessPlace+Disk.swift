import DrakkarModel
import Foundation

extension ClaudeHeadlessPlace {
    /// Checks the folders of `request` at their real paths.
    ///
    /// - Throws: ``AgentHeadlessRefusal`` with `.unusableFolder`.
    init(_ request: AgentHeadlessRequest) throws(AgentHeadlessRefusal) {
        try self.init(
            folder: FilePaths.realPath(of: request.folder),
            data: FilePaths.realPath(of: request.dataFolder),
            files: FilePaths.realPath(of: request.filesFolder),
            project: request.project.map(FilePaths.realPath(of:)),
            isFolder: FilePaths.isFolder(atPath:)
        )
    }
}
