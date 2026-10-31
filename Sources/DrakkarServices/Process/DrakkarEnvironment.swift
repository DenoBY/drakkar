/// Environment variables Drakkar sets in the processes it starts, whatever agent runs there.
package enum DrakkarEnvironment {
    /// Secret of the running Drakkar; requests without it are refused, and processes that carry it
    /// were started by this Drakkar.
    package static let token = "DRAKKAR_TOKEN"
}
