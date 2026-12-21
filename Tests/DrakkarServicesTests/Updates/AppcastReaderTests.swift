import Foundation
import Testing

@testable import DrakkarServices

@Suite("Appcast reader")
struct AppcastReaderTests {
    private static let feed = "<rss><channel><item><sparkle:version>0.5.0</sparkle:version></item></channel></rss>"

    private func read(_ host: String) async throws(AppcastError) -> [String] {
        let reader = AppcastReader(configuration: {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [PlayedSite.self]
            return configuration
        })
        guard let url = URL(string: "https://\(host)/appcast.xml") else { throw .unreadable }
        return try await reader.read(url, userAgent: "Drakkar/0.4.0 Sparkle/2").items.map(\.version)
    }

    @Test("It reads the releases, asking in Sparkle's name")
    func reads() async throws {
        #expect(try await read("feed.test") == ["0.5.0"])
    }

    @Test(
        "An appcast not sent, refused or not an appcast is an error",
        arguments: [
            ("offline.test", AppcastError.notSent(code: NSURLErrorNotConnectedToInternet)),
            ("broken.test", .refused(status: 500)),
            ("portal.test", .unreadable),
        ]
    )
    func fails(host: String, expected: AppcastError) async {
        await #expect(throws: expected) { try await read(host) }
    }

    private final class PlayedSite: URLProtocol {
        override static func canInit(with request: URLRequest) -> Bool { true }
        override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}

        override func startLoading() {
            guard let url = request.url, url.host() != "offline.test" else {
                client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
                return
            }
            let isAsked = request.value(forHTTPHeaderField: "User-Agent") == "Drakkar/0.4.0 Sparkle/2"
            let status = url.host() == "broken.test" || !isAsked ? 500 : 200
            let body = url.host() == "portal.test" ? "<html></html>" : AppcastReaderTests.feed
            if let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil) {
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            }
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}
