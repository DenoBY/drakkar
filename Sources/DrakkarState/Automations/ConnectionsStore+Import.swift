import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

extension ConnectionsStore {
    /// The word for where Import reads, such as `Claude`; `nil` when the agent keeps no servers of the user's.
    package var importSource: String? {
        importFile == nil ? nil : adapters.defaultAgent.kind.name.capitalized
    }

    var importFile: URL? {
        adapters.defaultAgent.connectionsFile(environment: environment, home: services?.home ?? URL(filePath: "/"))
    }

    /// The file Import reads as the page names it, such as `~/.claude.json`.
    package var importPlace: String? {
        guard let path = importFile?.path(percentEncoded: false) else { return nil }
        let home = PathKey.plain(services?.home ?? URL(filePath: "/"))
        return PathKey.tilde(path, home: home)
    }

    /// Reads what can be imported from the agent's own settings; the file is never written.
    ///
    /// - Returns: The servers it offers, taken names left out with a reason.
    /// - Throws: `ConnectionConfigError` when the file can't be read at all.
    package func importOffer() async throws(ConnectionConfigError) -> ConnectionImport {
        guard let services,
            let file = adapters.defaultAgent.connectionsFile(environment: environment, home: services.home)
        else {
            return ConnectionImport()
        }
        // What comes in comes outside folders, where a folder's name and Drakkar's own are taken too.
        let names = snapshot.entries.map(\.name)
        let taken = Set(names.filter { ConnectionName.folder(of: $0) == nil })
            .union(snapshot.folderNames).union(names.map(ConnectionName.flat)).union([ConnectionName.reserved])
        return try await ConnectionImporter.read(file: file, taken: taken)
    }

    /// Adds what the user chose in Import: values go to Keychain first; one a sign-in may serve is tested at once.
    ///
    /// - Parameter imported: A connection and its values from ``importOffer()``.
    /// - Throws: `AutomationActionError`.
    package func add(_ imported: ImportedConnection) async throws(AutomationActionError) {
        guard let book else { throw .noSuchAutomation }
        let values = SecretValue.wrapping(imported.secrets.values)
        try await calling { () async throws(HostError) in
            try await book.importConnection(imported.connection, values: values)
        }
        await refresh()
        testing.testIfSignInServes(imported.connection.name)
    }
}
