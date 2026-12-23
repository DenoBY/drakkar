import DrakkarModel
import DrakkarTestSupport
import Foundation

@testable import DrakkarServices

extension ConnectionsConfig {
    func editFile(_ connection: Connection) throws {
        try editConnectionsFile(in: requestsFile.url.deletingLastPathComponent(), connection)
    }
}
