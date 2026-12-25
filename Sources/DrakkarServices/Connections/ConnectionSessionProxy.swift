import DrakkarModel
import Foundation
import Network
import Synchronization

extension URLSessionConfiguration {
    func reach(_ address: String, through proxy: AgentProxy?) {
        guard let proxy, let parts = proxy.parts else { return }
        guard proxy.takes(address), let number = UInt16(parts.portInUse), let port = NWEndpoint.Port(rawValue: number)
        else {
            connectionProxyDictionary = [:]
            return
        }
        let host = parts.host.trimmingCharacters(in: ["[", "]"])
        let isPlain = URLComponents(string: address)?.scheme?.lowercased() == "http"
        // Squid and the like open tunnels to port 443 only: plain http is asked of the proxy itself, as curl does.
        if isPlain, parts.scheme == "http" {
            connectionProxyDictionary = [
                kCFNetworkProxiesHTTPEnable: 1,
                kCFNetworkProxiesHTTPProxy: host,
                kCFNetworkProxiesHTTPPort: Int(number),
            ]
            if let credentials = proxy.credentials {
                let pair = Data("\(credentials.user):\(credentials.password)".utf8).base64EncodedString()
                httpAdditionalHeaders = ["Proxy-Authorization": "Basic \(pair)"]
            }
            return
        }
        var tunnel = ProxyConfiguration(
            httpCONNECTProxy: .hostPort(host: NWEndpoint.Host(host), port: port),
            tlsOptions: parts.scheme == "https" ? NWProtocolTLS.Options() : nil
        )
        tunnel.allowFailover = false
        if let credentials = proxy.credentials {
            tunnel.applyCredential(username: credentials.user, password: credentials.password)
        }
        proxyConfigurations = [tunnel]
    }
}

final class ConnectionSessionGuard: NSObject, URLSessionTaskDelegate, Sendable {
    private let proxyAskedToSignIn = Mutex(false)

    func reason(of error: any Error) -> String? {
        let macOSBlockedPlainHTTP = (error as? URLError)?.code == .appTransportSecurityRequiresSecureConnection
        guard !macOSBlockedPlainHTTP else { return nil }
        let refusedSignIn = proxyAskedToSignIn.withLock { $0 } || (error as? POSIXError)?.code == .EAUTH
        return refusedSignIn ? ConnectionFailure.proxyRefusedSignIn : ErrorText.of(error)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        // Unanswered, the request would wait for a password nobody types until its limit.
        guard challenge.protectionSpace.isProxy() else { return (.performDefaultHandling, nil) }
        proxyAskedToSignIn.withLock { $0 = true }
        return (.cancelAuthenticationChallenge, nil)
    }
}
