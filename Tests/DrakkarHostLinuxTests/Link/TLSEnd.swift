import DrakkarModel
import DrakkarTestSupport
import Foundation
import NIOCore
import NIOPosix
import NIOSSL

@testable import DrakkarHostLinux

final class TestCertificates: Sendable {
    enum Leaf: String, CaseIterable {
        case good, foreign, expired
        case otherName = "other-name"
    }

    private let folder: TempFolder
    var root: String { path("root.crt") }

    init() async throws {
        folder = try TempFolder()
        // `openssl ca` alone sets the dates of a certificate that is over.
        let script = """
            set -eu; cd "$1"
            new="-newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes"
            for ca in root other; do openssl req -x509 $new -keyout $ca.key -out $ca.crt -days 2 -subj "/CN=$ca"; done
            leaf() {
                openssl req $new -keyout $1.key -out $1.csr -subj "/CN=$1"
                printf '[a]\\ndatabase=index.%s\\nserial=serial.%s\\nnew_certs_dir=.\\ndefault_md=sha256\\npolicy=p\\n' $1 $1 >$1.cnf
                printf 'x509_extensions=e\\nrand_serial=yes\\n[p]\\ncommonName=supplied\\n[e]\\nsubjectAltName=%s\\n' $2 >>$1.cnf
                : >index.$1
                openssl ca -batch -notext -config $1.cnf -name a -cert $3.crt -keyfile $3.key -in $1.csr -out $1.crt \\
                    -startdate $4 -enddate $5
            }
            leaf good DNS:localhost,DNS:relay.test root 20200101000000Z 20491231000000Z
            leaf other-name DNS:elsewhere.test root 20200101000000Z 20491231000000Z
            leaf foreign DNS:localhost,DNS:relay.test other 20200101000000Z 20491231000000Z
            leaf expired DNS:localhost,DNS:relay.test root 20200101000000Z 20210101000000Z
            """
        let made = try await TestProcesses().run(
            ProcessRequest(executable: "sh", arguments: ["-c", script, "sh", folder.url.path(percentEncoded: false)])
        )
        guard made.status == 0 else { throw FixtureError(description: made.stderrText) }
    }

    func path(_ name: String) -> String {
        folder.url.appending(path: name).path(percentEncoded: false)
    }
}

final class TLSEnd: Sendable {
    private let channel: any Channel
    var port: Int { channel.localAddress?.port ?? 0 }

    init(
        to port: Int,
        certificates: TestCertificates,
        leaf: TestCertificates.Leaf = .good,
        newest: TLSVersion? = nil
    ) throws {
        var configuration = TLSConfiguration.makeServerConfiguration(
            certificateChain: try NIOSSLCertificate.fromPEMFile(certificates.path("\(leaf.rawValue).crt"))
                .map { .certificate($0) },
            privateKey: .privateKey(
                try NIOSSLPrivateKey(file: certificates.path("\(leaf.rawValue).key"), format: .pem)
            )
        )
        configuration.maximumTLSVersion = newest
        configuration.minimumTLSVersion = .tlsv1
        configuration.applicationProtocols = ["http/1.1"]
        let context = try NIOSSLContext(configuration: configuration)
        channel = try ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .childChannelInitializer { near in
                near.eventLoop.makeCompletedFuture {
                    try near.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: context))
                }.flatMap {
                    ClientBootstrap(group: near.eventLoop).channelInitializer { far in
                        far.eventLoop.makeCompletedFuture {
                            try far.pipeline.syncOperations.addHandler(PassOn(to: near))
                        }
                    }.connect(host: "127.0.0.1", port: port)
                }.flatMapThrowing { far in
                    try near.pipeline.syncOperations.addHandler(PassOn(to: far))
                }
            }
            .bind(host: "127.0.0.1", port: 0).wait()
    }

    deinit { channel.close(promise: nil) }
}

private final class PassOn: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer

    private let other: any Channel

    init(to other: any Channel) {
        self.other = other
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        other.writeAndFlush(Self.unwrapInboundIn(data), promise: nil)
    }

    func channelReadComplete(context: ChannelHandlerContext) {
        let near = context.channel
        guard !other.isWritable else { return }
        near.setOption(.autoRead, value: false).whenComplete { _ in }
        other.writeAndFlush(ByteBuffer()).whenComplete { _ in
            near.setOption(.autoRead, value: true).whenComplete { _ in }
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        other.close(promise: nil)
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        context.close(promise: nil)
    }
}
