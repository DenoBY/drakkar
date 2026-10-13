import Foundation

/// A published Drakkar release.
package struct Release: Sendable, Hashable {
    /// Version without the `v` of the tag: `0.2.0`.
    package var version: String
    /// The release page, where the download is.
    package var page: URL

    package init(version: String, page: URL) {
        self.version = version
        self.page = page
    }
}

/// Why the latest release could not be read.
package enum ReleaseFeedError: Error, Sendable, Hashable {
    /// No connection, or the request timed out.
    case unreachable(String)
    /// The server answered with an HTTP error.
    case status(Int)
    /// The answer was not a published release.
    case unreadable
}

/// Reads the latest published release.
package protocol ReleaseFeed: Sendable {
    /// The newest release that is not a draft or pre-release.
    ///
    /// - Throws: `ReleaseFeedError`.
    func latest() async throws(ReleaseFeedError) -> Release
}

/// `ReleaseFeed` on the GitHub Releases API: `GET /repos/<repository>/releases/latest`.
package struct GitHubReleaseFeed: ReleaseFeed {
    /// Sends a request and returns the body with the response; replaced in tests.
    package typealias Fetch = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    private static let timeout: TimeInterval = 20
    private let repository: String
    private let fetch: Fetch

    /// Creates a feed of `repository` (`owner/name`).
    package init(repository: String, fetch: @escaping Fetch = { try await URLSession.shared.data(for: $0) }) {
        self.repository = repository
        self.fetch = fetch
    }

    package func latest() async throws(ReleaseFeedError) -> Release {
        guard let url = URL(string: "https://api.github.com/repos/\(repository)/releases/latest") else {
            throw .unreadable
        }
        var request = URLRequest(url: url, timeoutInterval: Self.timeout)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await fetch(request)
        } catch {
            throw .unreachable((error as NSError).localizedDescription)
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw .status(http.statusCode)
        }
        return try Self.parse(data)
    }

    /// The release in a `releases/latest` answer.
    ///
    /// GitHub already leaves drafts and pre-releases out of `latest`; one marked so anyway is refused,
    /// and so is a page that is not on `https://github.com`, since the app opens it.
    ///
    /// - Throws: `ReleaseFeedError.unreadable`.
    static func parse(_ data: Data) throws(ReleaseFeedError) -> Release {
        let body: Body
        do {
            body = try JSONDecoder().decode(Body.self, from: data)
        } catch {
            throw .unreadable
        }
        guard body.draft != true, body.prerelease != true, let page = URL(string: body.htmlURL),
            page.scheme == "https", page.host() == "github.com"
        else { throw .unreadable }
        let version = body.tagName.hasPrefix("v") ? String(body.tagName.dropFirst()) : body.tagName
        return Release(version: version, page: page)
    }

    private struct Body: Decodable {
        var tagName: String
        var htmlURL: String
        var draft: Bool?
        var prerelease: Bool?

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case htmlURL = "html_url"
            case draft, prerelease
        }
    }
}
