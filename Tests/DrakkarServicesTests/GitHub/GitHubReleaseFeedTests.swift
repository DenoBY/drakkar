import Foundation
import Testing

@testable import DrakkarServices

@Suite("GitHub release feed")
struct GitHubReleaseFeedTests {
    private static let latest = #"""
        {"tag_name": "v0.2.0", "html_url": "https://github.com/DenoBY/drakkar/releases/tag/v0.2.0",
         "draft": false, "prerelease": false, "assets": []}
        """#

    private func feed(status: Int = 200, body: String) -> GitHubReleaseFeed {
        GitHubReleaseFeed(repository: "DenoBY/drakkar") { request in
            let response = HTTPURLResponse(
                url: request.url ?? URL(filePath: "/"),
                statusCode: status,
                httpVersion: nil,
                headerFields: nil
            )
            return (Data(body.utf8), response ?? URLResponse())
        }
    }

    @Test("The latest release gives its version without the v and its page")
    func parsesLatest() async throws {
        let release = try await feed(body: Self.latest).latest()
        #expect(release.version == "0.2.0")
        #expect(release.page.absoluteString == "https://github.com/DenoBY/drakkar/releases/tag/v0.2.0")
    }

    @Test("Drafts, pre-releases and pages off github.com are refused")
    func refusesUnpublished() throws {
        let draft = #"{"tag_name": "v1", "html_url": "https://github.com/x", "draft": true}"#
        let pre = #"{"tag_name": "v1", "html_url": "https://github.com/x", "prerelease": true}"#
        let foreign = #"{"tag_name": "v1", "html_url": "http://evil.example/x"}"#
        for body in [draft, pre, foreign, "not json"] {
            #expect(throws: ReleaseFeedError.unreadable) { try GitHubReleaseFeed.parse(Data(body.utf8)) }
        }
    }

    @Test("An HTTP error is reported with its status")
    func httpError() async {
        await #expect(throws: ReleaseFeedError.status(404)) { try await feed(status: 404, body: "{}").latest() }
    }
}
