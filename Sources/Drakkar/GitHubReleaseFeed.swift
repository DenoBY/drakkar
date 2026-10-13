import DrakkarState
import Foundation

/// `ReleaseFeed` on the GitHub Releases API: `GET /repos/<repository>/releases/latest`.
///
/// `releases/latest` already leaves out drafts and pre-releases.
nonisolated struct GitHubReleaseFeed: ReleaseFeed {
    private static let timeout: TimeInterval = 20

    /// `owner/name` on GitHub.
    let repository: String

    func latest() async throws(ReleaseFeedError) -> Release {
        guard let url = URL(string: "https://api.github.com/repos/\(repository)/releases/latest") else {
            throw .unreadable
        }
        var request = URLRequest(url: url, timeoutInterval: Self.timeout)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw .unreachable((error as NSError).localizedDescription)
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw .status(http.statusCode)
        }
        guard let body = try? JSONDecoder().decode(Body.self, from: data), let page = URL(string: body.htmlURL) else {
            throw .unreadable
        }
        let version = body.tagName.hasPrefix("v") ? String(body.tagName.dropFirst()) : body.tagName
        return Release(version: version, page: page)
    }

    private struct Body: Decodable {
        var tagName: String
        var htmlURL: String

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case htmlURL = "html_url"
        }
    }
}
