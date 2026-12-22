import DrakkarLocalFiles
import DrakkarModel
import Foundation

package protocol SignInCheckMachine: Sendable {
    func stand(_ setup: SignInSetup) async throws -> SignInStand
}

package struct SignInSetup: Sendable {
    package var folder: URL
    package var lockWaitLimit: Duration
    package var now: @Sendable () -> Date
    package var authorizationServer: @Sendable (Ask) -> Reply

    package struct Ask: Sendable {
        package var path: String
        package var form: [String: String]

        package init(path: String, body: String) {
            self.path = path
            form = [:]
            for pair in body.split(separator: "&") {
                let parts = pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding ?? "" }
                if let name = parts.first { form[name] = parts.count > 1 ? parts[1] : "" }
            }
        }
    }

    package struct Reply: Sendable {
        package var status: Int
        package var body = ""
        package var hold: Latch?
    }
}

package struct SignInStand: Sendable {
    package typealias Authorization =
        @Sendable (_ connection: String, _ rejected: String?) async throws -> String?
    package typealias Keep =
        @Sendable (_ record: MCPSignIn, _ connection: String, _ unlessRenamedSince: Int?) async throws -> Bool

    package let serverURL: String
    package let issuer: String
    package let addConnectionToServerURL: @Sendable (String) async throws -> Void
    package let keep: Keep
    package let renames: @Sendable (String) -> Int
    package let lockAsAnotherHolder: @Sendable ([String]) async -> SignInLocks.Held?
    package let record: @Sendable (String) async throws -> MCPSignIn?
    package let authorization: Authorization
    package let signOut: @Sendable (String) async throws -> Void
    package let noteClientUnknown: @Sendable (_ clientId: String, _ connection: String) async throws -> Void
    package let rename: @Sendable (_ from: String, _ to: String) async throws -> Void
    package let deleteAndAwaitRevocation: @Sendable (String) async throws -> Void
    private let keptWhileTheTestRuns: any Sendable

    package init(
        serverURL: String,
        issuer: String,
        kept: any Sendable = 0,
        add: @escaping @Sendable (String) async throws -> Void,
        keep: @escaping Keep,
        renames: @escaping @Sendable (String) -> Int,
        lock: @escaping @Sendable ([String]) async -> SignInLocks.Held?,
        record: @escaping @Sendable (String) async throws -> MCPSignIn?,
        authorization: @escaping Authorization,
        signOut: @escaping @Sendable (String) async throws -> Void,
        noteClientUnknown: @escaping @Sendable (_ clientId: String, _ connection: String) async throws -> Void,
        rename: @escaping @Sendable (_ from: String, _ to: String) async throws -> Void,
        delete: @escaping @Sendable (String) async throws -> Void
    ) {
        self.serverURL = serverURL
        self.issuer = issuer
        keptWhileTheTestRuns = kept
        addConnectionToServerURL = add
        self.keep = keep
        self.renames = renames
        lockAsAnotherHolder = lock
        self.record = record
        self.authorization = authorization
        self.signOut = signOut
        self.noteClientUnknown = noteClientUnknown
        self.rename = rename
        deleteAndAwaitRevocation = delete
    }
}
