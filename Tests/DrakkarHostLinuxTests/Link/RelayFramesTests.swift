import DrakkarLink
import DrakkarTestSupport
import NIOCore
import NIOPosix
import NIOWebSocket
import Testing

@testable import DrakkarHostLinux

@Suite(.hangGuard)
struct RelayFramesTests {
    @Test func pongsNobodyTakesDoNotPileUp() async throws {
        let server = try LocalServer { $0.waitForEnd() }
        let channel = try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .connect(host: "127.0.0.1", port: server.port).get()
        let sent = try await channel.eventLoop.submit { () throws -> [[UInt8]] in
            let dam = Dam()
            let pipeline = channel.pipeline.syncOperations
            try pipeline.addHandlers([dam, RelayFrames(arrivals: .ofSocket(), cutter: SocketCutter())])
            for number in UInt8(1)...100 {
                let ping = WebSocketFrame(fin: true, opcode: .ping, data: ByteBuffer(bytes: [number]))
                pipeline.fireChannelRead(NIOAny(ping))
            }
            let held = dam.pongs
            dam.letGo()
            return [held, dam.pongs]
        }.get()
        #expect(sent == [[1], [1, 100]])
        try await channel.close()
    }
}

private final class Dam: ChannelOutboundHandler {
    typealias OutboundIn = WebSocketFrame

    private(set) var pongs: [UInt8] = []
    private var promises: [EventLoopPromise<Void>] = []

    func write(context: ChannelHandlerContext, data: NIOAny, promise: EventLoopPromise<Void>?) {
        let frame = Self.unwrapOutboundIn(data)
        if frame.opcode == .pong { pongs += Array(frame.data.readableBytesView) }
        if let promise { promises.append(promise) }
    }

    func letGo() {
        while let promise = promises.popLast() { promise.succeed() }
    }
}
