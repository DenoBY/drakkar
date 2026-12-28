import DrakkarLink
import NIOCore
import NIOWebSocket

final class RelayFrames: ChannelInboundHandler {
    typealias InboundIn = WebSocketFrame
    typealias OutboundOut = WebSocketFrame

    private static let normalClosure: UInt16 = 1000
    private static let protocolError: UInt16 = 1002
    private static let notUTF8: UInt16 = 1007
    private static let refused: UInt16 = 1008

    private let arrivals: Inbox<RelaySocketEvent>
    private let cutter: SocketCutter
    private var pulse: RelayPulse?
    private var context: ChannelHandlerContext?
    private var isOver = false
    private var isAnswering = false
    private var unansweredPing: ByteBuffer?

    init(arrivals: Inbox<RelaySocketEvent>, cutter: SocketCutter) {
        self.arrivals = arrivals
        self.cutter = cutter
    }

    func start(_ pulse: RelayPulse) {
        guard !isOver else { return }
        self.pulse = pulse
        pulse.start()
    }

    func ping() {
        if let context { write(.ping, ByteBuffer(), over: context) }
    }

    func close() {
        end(saying: Self.normalClosure)
    }

    func handlerAdded(context: ChannelHandlerContext) { self.context = context }

    func handlerRemoved(context: ChannelHandlerContext) { self.context = nil }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard !isOver else { return }
        pulse?.heard()
        let frame = Self.unwrapInboundIn(data)
        // RFC 6455, 5.1 and 5.2: a server masks nothing, and nobody agreed on an extension.
        guard frame.maskKey == nil, !frame.rsv1, !frame.rsv2, !frame.rsv3 else {
            return end(saying: Self.protocolError)
        }
        var bytes = frame.data
        switch frame.opcode {
        case .text:
            guard let text = String(validating: bytes.readableBytesView, as: UTF8.self) else {
                return end(saying: Self.notUTF8)
            }
            take(.text(text))
        case .binary: take(.bytes(Array(bytes.readableBytesView)))
        case .ping:
            unansweredPing = bytes
            answerPing(context)
        case .pong: break
        case .connectionClose:
            let code = bytes.readInteger(as: UInt16.self)
            if let code { _ = arrivals.put(.closed(code: code), byteCount: 0) }
            end(saying: code ?? Self.normalClosure)
        default: end(saying: Self.protocolError)
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        over()
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        end(saying: Self.protocolError)
    }

    private func take(_ message: RelaySocketMessage) {
        if !arrivals.put(message) { end(saying: Self.refused) }
    }

    /// One at a time, then the newest: whoever pings and reads nothing would fill the memory with pongs.
    private func answerPing(_ context: ChannelHandlerContext) {
        guard !isOver, !isAnswering, let bytes = unansweredPing.take() else { return }
        isAnswering = true
        let sent = context.eventLoop.makePromise(of: Void.self)
        sent.futureResult.assumeIsolated().whenSuccess { [self] _ in
            isAnswering = false
            answerPing(context)
        }
        write(.pong, bytes, over: context, promise: sent)
    }

    private func end(saying code: UInt16) {
        guard !isOver else { return }
        over()
        if let context { write(.connectionClose, ByteBuffer(integer: code), over: context) }
        cutter.cut()
    }

    private func over() {
        guard !isOver else { return }
        isOver = true
        pulse?.stop()
        arrivals.finish()
    }

    private func write(
        _ opcode: WebSocketOpcode,
        _ data: ByteBuffer,
        over context: ChannelHandlerContext,
        promise: EventLoopPromise<Void>? = nil
    ) {
        let frame = WebSocketFrame(fin: true, opcode: opcode, maskKey: .random(), data: data)
        context.writeAndFlush(Self.wrapOutboundOut(frame), promise: promise)
    }
}

/// Closes the socket under TLS, which would first wait for the other side's goodbye: a cut network never brings it.
final class SocketCutter: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer

    private var context: ChannelHandlerContext?

    func handlerAdded(context: ChannelHandlerContext) { self.context = context }

    func handlerRemoved(context: ChannelHandlerContext) { self.context = nil }

    func cut() {
        context?.close(promise: nil)
    }
}
