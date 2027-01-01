import DrakkarProtocol
import Synchronization

package final class LinkTransport: HostTransport {
    private let channel: ChannelInlet
    private let connection: any ChannelCarrier

    init(channel: ChannelInlet, connection: any ChannelCarrier) {
        self.channel = channel
        self.connection = connection
    }

    /// Finishes whatever ended the channel, so its end says nothing about the bytes being whole; ``end`` says why.
    package var incoming: AsyncStream<[UInt8]> { channel.bytes }

    package var end: ChannelEnd? { channel.end }

    /// Holds one message at most: the connection above can drop of a late terminal only what it still has.
    package func send(_ bytes: [UInt8]) async throws(TransportClosed) {
        try await connection.send(bytes, on: channel.number)
    }

    package func close() async {
        await connection.close(channel.number)
    }
}

protocol ChannelCarrier: Sendable {
    func send(_ bytes: [UInt8], on number: ChannelNumber) async throws(TransportClosed)
    func close(_ number: ChannelNumber) async
}

/// The transport and the connection both hold it, and not each other.
final class ChannelInlet: Sendable {
    let number: ChannelNumber
    private let inbox = Inbox<[UInt8]>(mostBytes: InboxLimit.channel)
    private let ended = Mutex<ChannelEnd?>(nil)

    init(number: ChannelNumber) {
        self.number = number
    }

    var bytes: AsyncStream<[UInt8]> { inbox.elements }

    var end: ChannelEnd? { ended.withLock { $0 } }

    func received(_ bytes: [UInt8]) -> Bool {
        inbox.put(bytes, byteCount: bytes.count)
    }

    func finish(_ reason: ChannelEnd) {
        ended.withLock { $0 = $0 ?? reason }
        inbox.finish()
    }
}
