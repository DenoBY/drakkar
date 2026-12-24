#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// The exceptions of `NO_PROXY` the programs Drakkar starts keep: what listens on loopback, Drakkar's hooks among it,
/// must not go through a proxy, which would refuse 127.0.0.1.
package enum NoProxy {
    /// The loopback hosts every `NO_PROXY` Drakkar sets holds.
    package static let loopbackHosts = ["127.0.0.1", "localhost"]

    /// The names of the exceptions, both spellings tools read.
    package static let names = ["NO_PROXY", "no_proxy"]

    /// The exceptions an agent's settings carry while Drakkar sets it no proxy: those it would have anyway, with
    /// loopback added.
    ///
    /// A proxy of the user's own settings would take the hooks, which go to Drakkar on 127.0.0.1, when the user's own
    /// `NO_PROXY` there leaves loopback out: settings put their `env` over the environment, and the settings Drakkar
    /// starts the agent with go over the user's.
    ///
    /// - Parameters:
    ///   - settings: The variables of the user's own settings `env`, which win over the environment.
    ///   - environment: The environment the agent starts in.
    /// - Returns: `NO_PROXY` and `no_proxy`, the same in both.
    package static func keepingLoopback(settings: [String: String], environment: [String: String]) -> [String: String] {
        let value = adding(loopbackHosts, to: names.map { settings[$0] ?? environment[$0] })
        return Dictionary(uniqueKeysWithValues: names.map { ($0, value) })
    }

    /// Returns the exceptions of `values` with `hosts` added, without duplicates.
    ///
    /// - Parameters:
    ///   - hosts: The hosts to add after those of `values`.
    ///   - values: The values of `NO_PROXY` and `no_proxy`, `nil` for one that is not set.
    /// - Returns: The exceptions, comma-separated.
    package static func adding(_ hosts: [String], to values: [String?]) -> String {
        var entries: [String] = []
        let existing = values.compactMap(\.self).flatMap { $0.split(separator: ",") }
        for entry in existing.map({ $0.trimming(.whitespaces) }) + hosts
        where !entry.isEmpty && !entries.contains(entry) {
            entries.append(entry)
        }
        return entries.joined(separator: ",")
    }

    /// Returns whether an entry of `exceptions` names `host`, as curl and the agents' tools read `NO_PROXY`: a host with
    /// its subdomains, one port of it, a range of addresses such as `10.0.0.0/8`, or `*` for every host.
    static func names(host: String, port: Int, in exceptions: String) -> Bool {
        let host = bare(host)
        return exceptions.split(separator: ",").contains { entry in
            let entry = entry.trimming(.whitespaces)
            if entry == "*" { return true }
            if entry.contains("/") { return isInRange(host, range: entry) }
            let (name, onlyPort) = apart(entry)
            guard !name.isEmpty, onlyPort == nil || onlyPort == port else { return false }
            return host == name || host.hasSuffix(".\(name)")
        }
    }

    private static func bare(_ host: String) -> String {
        var host = host.lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        if host.hasSuffix(".") { host.removeLast() }
        return host
    }

    private static func apart(_ entry: String) -> (host: String, port: Int?) {
        var name = entry[...]
        var port: Int?
        let isAddress = !name.hasPrefix("[") && name.count { $0 == ":" } > 1
        if !isAddress, let colon = name.lastIndex(of: ":"), let number = Int(name[name.index(after: colon)...]) {
            port = number
            name = name[..<colon]
        }
        if name.hasPrefix("*") { name.removeFirst() }
        if name.hasPrefix(".") { name.removeFirst() }
        return (bare(String(name)), port)
    }

    private static func isInRange(_ host: String, range: String) -> Bool {
        let parts = range.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let bits = Int(parts[1]), let network = addressBytes(bare(String(parts[0]))),
            let address = addressBytes(host), address.count == network.count, (0...network.count * 8).contains(bits)
        else { return false }
        return network.indices.allSatisfy { index in
            let kept = min(max(bits - index * 8, 0), 8)
            let mask = UInt8(truncatingIfNeeded: 0xFF00 >> kept)
            return network[index] & mask == address[index] & mask
        }
    }

    private static func addressBytes(_ text: String) -> [UInt8]? {
        for (family, count) in [(AF_INET, 4), (AF_INET6, 16)] {
            var bytes = [UInt8](repeating: 0, count: count)
            if inet_pton(family, text, &bytes) == 1 { return bytes }
        }
        return nil
    }
}
