/// However it ended, the stream was cut, not finished: only the protocol inside tells that an answer came whole.
package enum ChannelEnd: Error, Sendable, Hashable {
    case closedHere
    case closedThere
    case replaced
    case broken
    case expired
    case notAnswered
    case peerOffline
    case connectionEnded
    case overloaded
}
