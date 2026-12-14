import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A POST through `curl`: the host has no HTTP client of its own.
///
/// The address and the headers, which hold keys and tokens, go in a file of the request's own, mode 0600, and the body
/// through stdin: nothing of them is on the command line, which every user of the machine sees.
enum HostCurl {
    /// What came back: the head as `curl` dumps it, every response's, and the body.
    struct Answer {
        var head: String
        var body: Data
        var result: ProcessResult

        /// The status of the last response in the head, `nil` when there is none.
        var status: Int? {
            let lines = head.split(whereSeparator: \.isNewline).filter { $0.hasPrefix("HTTP/") }
            guard let last = lines.last else { return nil }
            let words = last.split(separator: " ")
            return words.count > 1 ? Int(words[1]) : nil
        }

        /// The value of header `name` in the last response, `nil` when it has none.
        func header(_ name: String) -> String? {
            for line in head.split(whereSeparator: \.isNewline).reversed() {
                guard let colon = line.firstIndex(of: ":") else { continue }
                if line[..<colon].trimming(.whitespaces).equalsIgnoringCase(name) {
                    return String(line[line.index(after: colon)...]).trimming(.whitespaces)
                }
            }
            return nil
        }
    }

    enum Failure: Error {
        /// The address has a line break, which would end its line of the request's file and start another option.
        case lineBreakInURL
        /// The request's file could not be written.
        case notWritten
        /// `curl` did not run, in its runner's words.
        case notRun(String)
    }

    /// What to post.
    struct Post {
        var url: String
        /// The headers; one with a line break in its name or value is left out.
        var headers: [String: String]
        var body: Data
        /// Whether `curl` fails on an HTTP error, keeping the body.
        var failsWithBody: Bool
        /// The most bytes the answer may bring.
        var answerLimit: Int
        var timeout: Duration
    }

    /// Posts `post`.
    ///
    /// - Parameters:
    ///   - post: The request.
    ///   - folder: Where the request's file is written, and removed after.
    ///   - processes: Runs `curl`.
    /// - Returns: The answer, also of a `curl` that failed.
    /// - Throws: ``Failure``.
    static func post(_ post: Post, folder: URL, processes: any ProcessRunner) async throws(Failure) -> Answer {
        let (url, headers, timeout) = (post.url, post.headers, post.timeout)
        guard !url.contains(where: \.isNewline) else { throw .lineBreakInURL }
        let call = folder.appending(path: "drakkar-mcp-\(UUID().uuidString.lowercased())", directoryHint: .isDirectory)
        let config = call.appending(path: "headers", directoryHint: .notDirectory)
        let head = call.appending(path: "head", directoryHint: .notDirectory)
        let lines = headers.keys.sorted().compactMap { name -> String? in
            guard let value = headers[name], !name.contains(where: \.isNewline), !value.contains(where: \.isNewline)
            else { return nil }
            return "header = \(quoted("\(name): \(value)"))"
        }
        do {
            try FileManager.default.createDirectory(
                at: call,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try StoredFile.write(
                Data((lines + ["url = \(quoted(url))"]).joined(separator: "\n").utf8),
                to: config,
                mode: 0o600
            )
        } catch {
            throw .notWritten
        }
        defer { try? FileManager.default.removeItem(at: call) }
        var request = ProcessRequest(
            executable: "/usr/bin/env",
            arguments: ["curl", "--silent", "--show-error"] + (post.failsWithBody ? ["--fail-with-body"] : []) + [
                "--proto", "=http,https", "--max-redirs", "0",
                "--max-time", "\(timeout.components.seconds)", "--max-filesize", "\(post.answerLimit)",
                "--config", config.path(percentEncoded: false), "--dump-header", head.path(percentEncoded: false),
                "--request", "POST", "--data-binary", "@-",
            ],
            environment: ["PATH": "/usr/local/bin:/usr/bin:/bin"],
            timeout: timeout + .seconds(5)
        )
        request.inheritsEnvironment = false
        request.input = post.body
        let result: ProcessResult
        do {
            result = try await processes.run(request)
        } catch {
            throw .notRun(ErrorText.of(error))
        }
        let headText = ((try? Data(contentsOf: head)) ?? Data()).lossyUTF8
        return Answer(head: headText, body: result.stdout, result: result)
    }

    /// curl's config quotes a value in double quotes, backslash and quote escaped.
    private static func quoted(_ text: String) -> String {
        "\"" + text.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"") + "\""
    }
}
