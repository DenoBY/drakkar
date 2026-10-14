import DrakkarCore
import DrakkarServices
import Foundation
import Observation

/// Settings › Languages: every language server, what was found for it, the search over them.
@Observable
package final class LanguageServersStore {
    /// The command just typed in a terminal for a missing server, and where.
    package struct InstallNote: Sendable, Hashable {
        /// Registry entry name of the row.
        package var language: String
        /// Name of the project whose tab got the shell pane.
        package var project: String

        package init(language: String, project: String) {
            self.language = language
            self.project = project
        }
    }

    /// Every row, before the search; empty until the first look finishes.
    package private(set) var listings: [LanguageServerListing] = []
    /// The last look was Check again, not the page opening or Settings coming to the front.
    package private(set) var checkedOnRequest = false
    /// Text in the search field over the list.
    package var query = ""
    /// The row whose command was typed in a terminal; cleared once the server is found.
    package var installing: InstallNote?

    @ObservationIgnored private let scanner: any LanguageServerScanning
    /// Grows with every look, so an older look that finishes later is dropped.
    @ObservationIgnored private var generation = 0

    /// Creates the store; nothing is looked up until ``check(onRequest:)``.
    package init(scanner: any LanguageServerScanning) {
        self.scanner = scanner
    }

    /// The user's `lsp.json`.
    package var userConfigPath: String { scanner.userConfigPath }

    /// The rows the search keeps, by group.
    package var groups: [(group: LanguageServerGroup, rows: [LanguageServerListing])] {
        LanguageServerCatalog.grouped(listings, matching: query)
    }

    /// `9 of 27 installed · checked when this page opened`; empty before the first look.
    package var summary: String {
        listings.isEmpty ? "" : LanguageServerCatalog.summary(listings, onRequest: checkedOnRequest)
    }

    /// Looks for every server again, off the main actor.
    ///
    /// - Parameter onRequest: True for Check again, which the line over the list then names.
    package func check(onRequest: Bool = false) {
        generation += 1
        let current = generation
        Task {
            let scan = await scanner.scan()
            // Re-check after await: a newer look may have started meanwhile.
            guard current == generation else { return }
            apply(LanguageServerCatalog.listings(scan), onRequest: onRequest)
        }
    }

    /// Creates the user's `lsp.json` when it is missing, for Open lsp.json.
    ///
    /// - Returns: The file's URL.
    /// - Throws: A file-system error when it cannot be created.
    package func prepareUserConfig() async throws -> URL {
        try await scanner.createUserConfigIfMissing()
        return URL(filePath: scanner.userConfigPath)
    }

    func apply(_ listings: [LanguageServerListing], onRequest: Bool) {
        self.listings = listings
        checkedOnRequest = onRequest
        if let installing, listings.first(where: { $0.language == installing.language })?.group != .notInstalled {
            self.installing = nil
        }
    }
}
