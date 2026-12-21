import DrakkarCore
import Foundation

/// Reads the appcast beside Sparkle, which does not read it while a downloaded update waits.
package struct AppcastReader: Sendable {
    private let configuration: @Sendable () -> URLSessionConfiguration

    package init() {
        self.init(configuration: { .ephemeral })
    }

    init(configuration: @escaping @Sendable () -> URLSessionConfiguration) {
        self.configuration = configuration
    }

    /// Reads the appcast at `url`.
    ///
    /// - Parameters:
    ///   - url: Where it is.
    ///   - userAgent: What to ask as, Sparkle's own words.
    /// - Returns: Its releases.
    /// - Throws: `AppcastError` when it was not sent whole or is not an appcast.
    @concurrent
    package func read(_ url: URL, userAgent: String) async throws(AppcastError) -> Appcast {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: configuration())
        defer { session.finishTasksAndInvalidate() }
        let answer: (data: Data, response: URLResponse)
        do {
            answer = try await session.data(for: request)
        } catch {
            throw .notSent(code: (error as NSError).code)
        }
        if let status = (answer.response as? HTTPURLResponse)?.statusCode, status != 200 {
            throw .refused(status: status)
        }
        guard let appcast = Appcast(xml: answer.data) else { throw .unreadable }
        return appcast
    }
}

/// Why the appcast was not read; only the log says it.
package enum AppcastError: Error, Equatable {
    /// The request failed with this code of `NSURLErrorDomain`.
    case notSent(code: Int)
    case refused(status: Int)
    case unreadable
}
