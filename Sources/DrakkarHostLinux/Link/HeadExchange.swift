import DrakkarLink
import NIOCore

struct AnswerHead {
    let status: Int
    private let fields: [(name: String, value: String)]

    init?(_ text: String) {
        let lines = text.split(separator: "\r\n")
        let words = (lines.first ?? "").split(separator: " ")
        guard words.count >= 2, words[0].hasPrefix("HTTP/1."), let status = Int(words[1]) else { return nil }
        self.status = status
        fields = lines.dropFirst().compactMap { line in
            guard let colon = line.firstIndex(of: ":") else { return nil }
            let value = line[line.index(after: colon)...].drop { $0 == " " || $0 == "\t" }
            return (line[..<colon].lowercased(), String(value.reversed().drop { $0 == " " || $0 == "\t" }.reversed()))
        }
    }

    subscript(name: String) -> String? { fields.first { $0.name == name }?.value }
}

// Not NIO's own upgrade: that one adds the handlers of what comes next a moment later, and an answer, a frame and the
// end of the connection that came in one read are lost.
final class HeadExchange<Value: Sendable>: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = ByteBuffer
    typealias InboundOut = ByteBuffer
    typealias OutboundOut = ByteBuffer

    private let request: String
    private let refusal: RelayDialFailure
    private let accept: (AnswerHead) throws -> Value
    private let done: EventLoopPromise<Value>
    private var answer = ByteBuffer()
    private var isOver = false

    init(
        _ request: String,
        orElse refusal: RelayDialFailure,
        done: EventLoopPromise<Value>,
        accept: @escaping (AnswerHead) throws -> Value
    ) {
        self.request = request
        self.refusal = refusal
        self.done = done
        self.accept = accept
    }

    func handlerAdded(context: ChannelHandlerContext) {
        context.writeAndFlush(Self.wrapOutboundOut(ByteBuffer(string: request)), promise: nil)
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard !isOver else { return context.fireChannelRead(data) }
        var part = Self.unwrapInboundIn(data)
        answer.writeBuffer(&part)
        let bytes = answer.readableBytesView
        guard let end = bytes.firstRange(of: Array("\r\n\r\n".utf8)) else {
            if bytes.count > 16 * 1024 { finish(.failure(refusal)) }
            return
        }
        guard let text = String(validating: bytes[..<end.lowerBound], as: UTF8.self), let head = AnswerHead(text) else {
            return finish(.failure(refusal))
        }
        do {
            finish(.success(try accept(head)))
        } catch {
            return finish(.failure(error))
        }
        answer.moveReaderIndex(to: end.upperBound)
        if answer.readableBytes > 0 { context.fireChannelRead(Self.wrapInboundOut(answer)) }
        context.pipeline.syncOperations.removeHandler(self, promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        finish(.failure(refusal))
        context.fireChannelInactive()
    }

    private func finish(_ result: Result<Value, any Error>) {
        guard !isOver else { return }
        isOver = true
        done.completeWith(result)
    }
}
