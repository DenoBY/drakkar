extension HostEngine {
    /// Who is at the other end of a connection, as the transport that took it knows.
    ///
    /// Never by the client's word: every process of the user reaches a server's socket, an agent there too, which could
    /// name itself anything and then allow its own asks.
    package enum Peer: Sendable, Hashable {
        /// The window of the app the engine runs in.
        case window
        /// Any process of the user: a Mac over ssh, or one of the machine's own.
        case socket
        #if DEBUG
            /// A test's or a scenario's stand-in for one who answers away from the agents' terminals.
            case responder
        #endif

        /// Whether agents wait for an answer from it: the others show the asks, but the user has the terminal there.
        var holdsAsks: Bool {
            switch self {
            case .window, .socket: false
            #if DEBUG
                case .responder: true
            #endif
            }
        }

        var mayAnswerAsks: Bool {
            switch self {
            case .window: true
            case .socket: false
            #if DEBUG
                case .responder: true
            #endif
            }
        }

        /// Whether it has tabs to retire and settings to save when the engine asks for it.
        var appliesWindowActions: Bool {
            switch self {
            case .window, .socket: true
            #if DEBUG
                case .responder: false
            #endif
            }
        }
    }
}
