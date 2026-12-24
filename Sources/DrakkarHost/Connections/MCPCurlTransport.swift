import DrakkarLocalFiles
import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A server's posts to an MCP server over HTTP, through `curl` (``HostCurl``): the host has no HTTP client of its own.
struct MCPCurlTransport: MCPHTTPTransport {
    /// What `curl` ends with when the answer is longer than it may bring.
    private static let answerTooLong: Int32 = 63

    let processes: any ProcessRunner
    let folder: URL
    let proxy: AgentProxy?

    func post(_ message: MCPHTTPMessage, answer: inout MCPHTTPAnswer) async throws(MCPClientError) {
        let proxy = proxy?.taking(message.address)
        let post = HostCurl.Post(
            url: message.address,
            headers: message.headers,
            body: message.body,
            answerLimit: MCPHTTPAnswer.limit,
            timeout: message.timeout,
            proxy: proxy
        )
        var problem: MCPClientError?
        var isEnough = false
        let ended: HostCurl.Answer
        do throws(HostCurl.Failure) {
            ended = try await HostCurl.post(post, folder: folder, processes: processes) { piece in
                do throws(MCPClientError) {
                    for byte in piece where try answer.take(byte) {
                        isEnough = true
                        break
                    }
                } catch {
                    problem = error
                    isEnough = true
                }
                return isEnough
            }
        } catch {
            switch error {
            case .lineBreakInURL, .notWritten: throw .notTried("The call could not be written.")
            case .notRun(let reason): throw .couldNotRun(program: "curl", reason: reason)
            }
        }
        if let problem { throw problem }
        let reason = ended.result.stderrText.trimming(.whitespacesAndNewlines)
        let words = reason.isEmpty ? "curl failed" : reason
        if let proxy, ended.status == 407 || ended.status == nil {
            let refusedSignIn = ended.status == 407 || (reason.contains("CONNECT") && reason.contains("407"))
            throw .notReachedThroughProxy(
                endpoint: proxy.endpoint,
                reason: refusedSignIn ? ConnectionFailure.proxyRefusedSignIn : words
            )
        }
        guard let status = ended.status else { throw .failed("Couldn't reach the server: \(words)") }
        answer.take(status: status, headers: ended.headers)
        guard answer.hasBodyToRead, !isEnough, !ended.result.succeeded else { return }
        guard ended.result.status != Self.answerTooLong else { throw .failed("The answer is too long.") }
        throw .failed("The server's answer broke off: \(words)")
    }

    func close() {}
}
