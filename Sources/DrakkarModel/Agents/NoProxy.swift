#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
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
}
