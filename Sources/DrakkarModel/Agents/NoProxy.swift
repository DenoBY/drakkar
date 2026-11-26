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
