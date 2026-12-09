#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// An HTTP or HTTPS proxy Drakkar starts agents with, as the user typed it.
///
/// Only HTTP and HTTPS proxies: an agent's tools read `HTTPS_PROXY` and `HTTP_PROXY`, and SOCKS there is not
/// something each of them speaks. The password goes into the URL the agents get, never into Drakkar's settings: the
/// Mac keeps it in Keychain, a server's host in its secrets.
package struct AgentProxy: Codable, Hashable, Sendable {
    /// `http://host:port` or `https://host:port`; without a scheme it is HTTP.
    package var address: String
    /// The user the proxy signs in, empty for none.
    package var user: String
    package var password: String
    /// The hosts that go around it, separated by commas: `NO_PROXY` without the loopback Drakkar adds.
    package var bypass: String

    package init(address: String, user: String = "", password: String = "", bypass: String = "") {
        self.address = address
        self.user = user
        self.password = password
        self.bypass = bypass
    }

    /// The variables of the proxy, both spellings each: `HTTPS_PROXY` and `HTTP_PROXY` with the user and password in
    /// the URL, and `NO_PROXY`.
    package static let variableNames: Set<String> = {
        let upper = ["HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY"]
        return Set(upper + upper.map { $0.lowercased() })
    }()

    /// The parts of ``address``; `nil` when it is not a proxy Drakkar can use.
    package var parts: AgentProxyAddress? {
        try? AgentProxyAddress(address)
    }

    /// Why ``address`` can't be used; `nil` when it can.
    package var problem: AgentProxyAddress.Problem? {
        do {
            _ = try AgentProxyAddress(address)
            return nil
        } catch {
            return error
        }
    }

    /// The URL the agents get, the user and password in it; `nil` when ``address`` can't be used.
    package var url: String? {
        guard let parts else { return nil }
        let user = user.trimming(.whitespacesAndNewlines)
        guard !user.isEmpty else { return parts.url(userInfo: parts.userInfo) }
        let encoded = AgentProxyAddress.percentEncoded(user)
        let info = password.isEmpty ? encoded : encoded + ":" + AgentProxyAddress.percentEncoded(password)
        return parts.url(userInfo: info)
    }

    /// The proxy with a user and password typed into ``address`` moved into ``user`` and ``password``, the address
    /// without them: Drakkar's settings keep the address in the clear, the password belongs in Keychain.
    ///
    /// The address's user replaces ``user``, its password ``password`` when it has one. They come out of any address,
    /// one of another scheme or one that can't be used too: the address is kept even then.
    package var credentialsApart: AgentProxy {
        let split = AgentProxyAddress.userInfoApart(address)
        guard let info = split.userInfo else { return self }
        let typed = AgentProxyAddress.credentials(of: info)
        return AgentProxy(
            address: split.address,
            user: typed.user,
            password: typed.password ?? password,
            bypass: bypass
        )
    }

    /// The URL with the password as dots, for what the user sees.
    package var maskedURL: String? {
        guard let parts else { return nil }
        let user = user.trimming(.whitespacesAndNewlines)
        guard !user.isEmpty else { return parts.url(userInfo: parts.userInfo.map(AgentProxyAddress.masked)) }
        return parts.url(userInfo: password.isEmpty ? user : user + ":••••")
    }

    /// `host:port` of the proxy, as Can't reach names it; the address as typed, without a user and password, when
    /// it can't be used.
    package var endpoint: String {
        parts?.endpoint ?? AgentProxyAddress.userInfoApart(address).address
    }

    /// The address for the screens: ``maskedURL``, else the address as typed without a user and password.
    package var shownAddress: String {
        maskedURL ?? AgentProxyAddress.userInfoApart(address).address
    }

    /// Whether the proxy listens on the machine it is set on: 127.0.0.0/8, `localhost` or `::1`.
    ///
    /// A server given such an address looks on itself, not where the proxy is.
    package var isLoopback: Bool {
        parts.map { AgentProxyAddress.isLoopback(host: $0.host) } ?? false
    }

    /// ``bypass`` with `extra` after it, comma-separated, each host once.
    package func bypassing(_ extra: [String]) -> String {
        NoProxy.adding(extra, to: [bypass])
    }

    /// The variables an agent starts with, ``variableNames``; empty when ``address`` can't be used.
    ///
    /// `NO_PROXY` holds the bypass and loopback: the agent's hooks go to Drakkar on 127.0.0.1, and a proxy would
    /// refuse them.
    package var variables: [String: String] {
        guard let url else { return [:] }
        let noProxy = bypassing(NoProxy.loopbackHosts)
        return [
            "HTTPS_PROXY": url, "https_proxy": url,
            "HTTP_PROXY": url, "http_proxy": url,
            "NO_PROXY": noProxy, "no_proxy": noProxy,
        ]
    }
}

/// The address of an HTTP or HTTPS proxy taken apart.
package struct AgentProxyAddress: Hashable, Sendable {
    /// Why an address can't be a proxy's.
    package enum Problem: Error, Hashable, Sendable {
        /// Nothing is typed.
        case empty
        /// It names another kind of proxy, such as SOCKS.
        case unsupportedScheme
        /// It names no host, or a port that is not a number.
        case invalid

        /// The words the Address field shows under it.
        package var words: String {
            switch self {
            case .empty: "Type the proxy’s address first"
            case .unsupportedScheme: "Only HTTP and HTTPS proxies are supported."
            case .invalid: "Type the address as http://host:port."
            }
        }
    }

    /// `http` or `https`.
    package var scheme: String
    /// The host, an IPv6 one in brackets.
    package var host: String
    /// The port as typed, `nil` when none is.
    package var port: String?
    /// The user and password typed in the address itself, still percent-encoded.
    package var userInfo: String?

    /// Takes `address` apart.
    ///
    /// - Throws: ``Problem`` when it can't be used.
    package init(_ address: String) throws(Problem) {
        var rest = Substring(address.trimming(.whitespacesAndNewlines))
        guard !rest.isEmpty else { throw .empty }
        scheme = "http"
        if let separator = rest.firstRange(of: "://") {
            scheme = rest[..<separator.lowerBound].lowercased()
            rest = rest[separator.upperBound...]
        }
        guard scheme == "http" || scheme == "https" else { throw .unsupportedScheme }
        if let slash = rest.firstIndex(of: "/") { rest = rest[..<slash] }
        userInfo = nil
        if let at = rest.lastIndex(of: "@") {
            userInfo = String(rest[..<at])
            rest = rest[rest.index(after: at)...]
        }
        (host, port) = try Self.hostAndPort(of: rest)
    }

    /// The host and port of `text`, `host:port` or `[v6]:port`, the port optional.
    private static func hostAndPort(of text: Substring) throws(Problem) -> (String, String?) {
        var host = text
        var port: String?
        if host.hasPrefix("[") {
            guard let close = host.firstIndex(of: "]") else { throw .invalid }
            let after = host[host.index(after: close)...]
            if after.hasPrefix(":") { port = String(after.dropFirst()) } else if !after.isEmpty { throw .invalid }
            host = host[...close]
        } else if let colon = host.lastIndex(of: ":") {
            port = String(host[host.index(after: colon)...])
            host = host[..<colon]
        }
        // An IPv6 host goes in brackets; any other with a colon left is not an address.
        guard !host.isEmpty, !host.contains(" "), host.hasPrefix("[") || !host.contains(":") else { throw .invalid }
        if let port {
            guard port.allSatisfy(\.isASCII), let number = Int(port), (1...65535).contains(number) else {
                throw .invalid
            }
        }
        return (String(host), port)
    }

    /// The port the proxy is asked on: the one typed, else the scheme's, 80 or 443.
    ///
    /// Written out in every URL: tools differ in the port of a proxy URL without one, curl takes 1080.
    package var portInUse: String {
        port ?? (scheme == "https" ? "443" : "80")
    }

    /// `host:port`, the port ``portInUse``.
    package var endpoint: String {
        "\(host):\(portInUse)"
    }

    /// The URL with `userInfo` before the host.
    func url(userInfo: String?) -> String {
        "\(scheme)://" + (userInfo.map { "\($0)@" } ?? "") + endpoint
    }

    /// `address` without the user and password before its host, whatever its scheme and whether it can be used, and
    /// that user info, still percent-encoded; `nil` for none.
    ///
    /// Everything before the last `@` after the scheme is taken for them: a password may hold `/` or `@` unencoded.
    package static func userInfoApart(_ address: String) -> (address: String, userInfo: String?) {
        let trimmed = address.trimming(.whitespacesAndNewlines)
        let start = trimmed.firstRange(of: "://")?.upperBound ?? trimmed.startIndex
        let rest = trimmed[start...]
        guard let at = rest.lastIndex(of: "@") else { return (trimmed, nil) }
        return (String(trimmed[..<start]) + String(rest[rest.index(after: at)...]), String(rest[..<at]))
    }

    /// Whether `host` is this machine: 127.0.0.0/8, `localhost` or `::1`.
    package static func isLoopback(host: String) -> Bool {
        let host = host.lowercased()
        return host == "localhost" || host.hasSuffix(".localhost") || host == "[::1]" || host == "::1"
            || isLoopbackIPv4(host)
    }

    private static func isLoopbackIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.first == "127"
            && parts.allSatisfy { part in
                (1...3).contains(part.utf8.count) && part.utf8.allSatisfy { (0x30...0x39).contains($0) }
                    && Int(part).map { $0 <= 255 } == true
            }
    }

    /// Whether the proxy of `address` listens on the machine it is set on; false for an address that can't be used.
    package static func isLoopback(_ address: String) -> Bool {
        (try? AgentProxyAddress(address)).map { isLoopback(host: $0.host) } ?? false
    }

    /// `text` with everything but letters, digits and `-._~` percent-encoded, as a URL's user and password are.
    static func percentEncoded(_ text: String) -> String {
        var encoded = ""
        for byte in text.utf8 {
            if isUnreserved(byte) {
                encoded.unicodeScalars.append(Unicode.Scalar(byte))
            } else {
                encoded += "%" + String(byte, radix: 16, uppercase: true).leftPadded(to: 2)
            }
        }
        return encoded
    }

    /// `text` with its percent-encoded bytes decoded; what is not a valid escape stays.
    static func percentDecoded(_ text: String) -> String {
        var bytes: [UInt8] = []
        let source = Array(text.utf8)
        var index = 0
        while index < source.count {
            if source[index] == UInt8(ascii: "%"), index + 2 < source.count,
                let high = hexValue(source[index + 1]), let low = hexValue(source[index + 2])
            {
                bytes.append(high << 4 | low)
                index += 3
            } else {
                bytes.append(source[index])
                index += 1
            }
        }
        return String(validating: bytes, as: UTF8.self) ?? text
    }

    /// The value of a hex digit, `nil` for another byte.
    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): byte - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): byte - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): byte - UInt8(ascii: "A") + 10
        default: nil
        }
    }

    /// The user and password of an address's user info, decoded; `nil` for a password it does not hold.
    static func credentials(of userInfo: String) -> (user: String, password: String?) {
        guard let colon = userInfo.firstIndex(of: ":") else { return (percentDecoded(userInfo), nil) }
        return (
            percentDecoded(String(userInfo[..<colon])),
            percentDecoded(String(userInfo[userInfo.index(after: colon)...]))
        )
    }

    /// The user info of an address with its password as dots.
    static func masked(_ userInfo: String) -> String {
        guard let colon = userInfo.firstIndex(of: ":") else { return userInfo }
        return userInfo[..<colon] + ":••••"
    }

    private static func isUnreserved(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
            UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"),
            UInt8(ascii: "~"):
            true
        default: false
        }
    }
}

extension String {
    /// The string with `0`s in front up to `width` characters.
    fileprivate func leftPadded(to width: Int) -> String {
        count >= width ? self : String(repeating: "0", count: width - count) + self
    }
}
