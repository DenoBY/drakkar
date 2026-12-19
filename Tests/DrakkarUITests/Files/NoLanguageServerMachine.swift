import DrakkarModel
import Foundation

/// A machine with no language servers: the views tested here start none.
struct NoLanguageServerMachine: LanguageServerMachine {
    func find(_ programs: [String]) async throws -> LanguageServerSearch {
        LanguageServerSearch(
            home: NSHomeDirectory(),
            cacheFolder: NSTemporaryDirectory(),
            processId: nil,
            programs: [:]
        )
    }

    func projectRoot(of file: String, repositoryRoot: String, markers: [String], project: String) async throws
        -> String
    {
        repositoryRoot
    }

    func hasProjectIndex(language: String, root: String, project: String) async throws -> Bool {
        true
    }

    func start(_ launch: LanguageServerLaunch) async throws -> any LanguageServerChannel {
        throw LanguageServerStartFailure.notInstalled
    }
}
