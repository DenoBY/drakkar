import DrakkarLink
import DrakkarProtocol
import NIOCore
import NIOWebSocket

final class NIORelaySocket: RelaySocket {
    let incoming: AsyncStream<RelaySocketEvent>
    private let channel: any Channel
    private let frames: NIOLoopBound<RelayFrames>
    private let pulse: RelayPulse

    init(
        incoming: AsyncStream<RelaySocketEvent>,
        channel: any Channel,
        frames: NIOLoopBound<RelayFrames>,
        pulse timing: RelayPulse.Timing
    ) {
        self.incoming = incoming
        self.channel = channel
        self.frames = frames
        let loop = channel.eventLoop
        let pulse = RelayPulse(timing) {
            loop.execute { frames.value.ping() }
        } silent: {
            loop.execute { frames.value.close() }
        }
        self.pulse = pulse
        loop.execute { frames.value.start(pulse) }
    }

    func send(_ message: RelaySocketMessage) async throws(TransportClosed) {
        let (opcode, data): (WebSocketOpcode, ByteBuffer) =
            switch message {
            case .text(let text): (.text, ByteBuffer(string: text))
            case .bytes(let bytes): (.binary, ByteBuffer(bytes: bytes))
            }
        do {
            try await channel.writeAndFlush(
                WebSocketFrame(fin: true, opcode: opcode, maskKey: .random(), data: data)
            ).get()
        } catch {
            throw TransportClosed()
        }
    }

    func checkNow(within patience: Duration) async {
        pulse.beatNow(within: patience)
    }

    func close() async {
        channel.eventLoop.execute { [frames] in frames.value.close() }
    }
}
