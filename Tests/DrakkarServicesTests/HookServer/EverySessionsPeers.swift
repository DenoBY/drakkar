import DrakkarModel

/// Connections whose callers run in whichever session is asked about: the pane a request names is always proven.
struct EverySessionsPeers: LoopbackPeers {
    func session(_ session: Int32, holdsConnectionFrom peerPort: UInt16, to port: UInt16) -> Bool {
        true
    }
}
