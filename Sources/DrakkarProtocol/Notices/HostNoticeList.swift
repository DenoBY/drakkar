import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The notices of a machine's host, through `notices.list`: what a client missed, a page at a time.
package struct HostNoticeList: Sendable {
    /// The notices standing after a place, from every page.
    package struct Listing: Sendable, Hashable {
        /// The notices standing posted after the place asked for, oldest first.
        package var notices: [HostNotice]
        /// The summary of those notices.
        package var summary: NoticeSummary
        /// The place to list after next time.
        package var position: NoticePosition
        /// True when the place asked for was none, or one the journal no longer tells about.
        package var complete: Bool
    }

    private let client: HostClient
    /// The most pages one listing reads: a journal longer than that is still summed up by its first page.
    static let pageLimit = 100

    package init(client: HostClient) {
        self.client = client
    }

    /// The notices standing after `position`, all pages read.
    ///
    /// - Parameter position: The place listed up to before; `nil` lists every notice standing.
    /// - Returns: The notices, the summary of all of them and the place to list after next time.
    /// - Throws: `HostError` when a call fails.
    package func standing(after position: NoticePosition?) async throws(HostError) -> Listing {
        let method = RPCMethod<NoticesCall, NoticesPage>("notices.list", changesState: false)
        var page = try await client.call(method, .list(after: position))
        var listing = Listing(
            notices: page.notices,
            summary: page.summary,
            position: page.position,
            complete: page.complete
        )
        var pages = 1
        while page.more, pages < Self.pageLimit {
            page = try await client.call(method, .list(after: page.position))
            let dismissed = Set(page.dismissed)
            listing.notices.removeAll { dismissed.contains($0.id) }
            listing.notices += page.notices
            listing.position = page.position
            pages += 1
        }
        return listing
    }
}
