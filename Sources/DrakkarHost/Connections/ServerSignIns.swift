import DrakkarLocalFiles
import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package typealias ServerSignIns = MachineSignIns<SignInFiles>

extension ConnectionStore {
    /// The server's sign-ins, their requests sent through `curl` with each request's file written in `folder`.
    package nonisolated func machineSignIns(processes: any ProcessRunner, folder: URL) -> ServerSignIns {
        machineSignIns(poster: CurlSignInPoster(processes: processes, folder: folder, proxy: proxy))
    }

    package nonisolated func machineSignIns(poster: any SignInPoster) -> ServerSignIns {
        MachineSignIns(store: signIns, locks: signInLocks, poster: poster, log: log, now: now)
    }
}

/// Sends a sign-in's requests through `curl`, the body through stdin: it holds a refresh token.
struct CurlSignInPoster: SignInPoster {
    static let requestLimit = Duration.seconds(20)
    /// The most bytes an answer may bring.
    private static let answerLimit = 1024 * 1024

    let processes: any ProcessRunner
    /// Where a request's file is written.
    let folder: URL
    let proxy: ConnectionProxySource
    var timeout: Duration = requestLimit

    func post(_ request: MCPOAuthRequest) async -> (status: Int, body: Data)? {
        let proxy = await proxy()?.taking(request.url.absoluteString)
        let answer: HostCurl.Answer
        do throws(HostCurl.Failure) {
            let post = HostCurl.Post(
                url: request.url.absoluteString,
                headers: request.headers,
                body: request.body,
                answerLimit: Self.answerLimit,
                timeout: timeout,
                proxy: proxy
            )
            answer = try await HostCurl.post(post, folder: folder, processes: processes)
        } catch {
            return nil
        }
        guard answer.result.succeeded, let status = answer.status else { return nil }
        return (status, answer.body)
    }
}
