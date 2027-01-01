import DrakkarModel
import Foundation
import Testing

@testable import DrakkarLink

struct PairingLinkTests {
    private let mac = AgreementPublicKey(leading: Array(repeating: 0xfb, count: 32))
    private let secret = PreSharedKey(leading: Array(repeating: 0xff, count: 32))

    private func text(_ bytes: [UInt8]) -> String {
        let plain = Data(bytes).base64EncodedString()
        return "https://drakkar.run/pair#"
            + plain.replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "")
    }

    private var bytes: [UInt8] { [1] + mac.bytes + secret.revealed + Array("relay.drakkar.run".utf8) }

    @Test func linkHasTheseBytesAndIsReadBack() throws {
        let link = PairingLink(mac: mac, secret: secret, relay: "relay.drakkar.run")
        #expect(link.revealed == text(bytes))
        #expect(link.revealed.hasPrefix("https://drakkar.run/pair#Afv7-_v7"))
        let read = try PairingLink(link.revealed)
        #expect(read.mac == mac && read.secret.revealed == secret.revealed && read.relay == "relay.drakkar.run")
        #expect(read.room(cryptography) == link.room(cryptography))
    }

    @Test func anotherVersionOrRelayIsRefused() {
        #expect(throws: PairingLink.Failure.otherVersion) { try PairingLink(text([2] + bytes.dropFirst())) }
        #expect(throws: PairingLink.Failure.otherVersion) { try PairingLink(text([2, 7])) }
        for relay in ["relay.example.com", "relay.drakkar.run.", "RELAY.drakkar.run", "relay.drakkar.run\u{0}", "r"] {
            #expect(throws: PairingLink.Failure.unknownRelay, "\(relay)") {
                try PairingLink(text(Array(bytes.prefix(65)) + Array(relay.utf8)))
            }
        }
    }

    @Test func otherTextIsNoLink() {
        let good = text(bytes)
        let body = good.dropFirst("https://drakkar.run/pair#".count)
        let others = [
            "", "https://drakkar.run/pair", "https://drakkar.run/pair#", "http://drakkar.run/pair#\(body)",
            "https://drakkar.run.example.com/pair#\(body)", "https://drakkar.run/pair?\(body)", " \(good)", "\(good)=",
            "\(good)\n", "\(good) ", good.replacing("-", with: "+"), good.replacing("_", with: "/"),
            text(Array(bytes.prefix(65))), text(Array(bytes.prefix(40))), text([1]), String(good.dropLast(3)) + "%%%",
        ]
        for other in others {
            #expect(throws: PairingLink.Failure.notALink, "\(other)") { try PairingLink(other) }
        }
        #expect(throws: PairingLink.Failure.unknownRelay) { try PairingLink(text(bytes.dropLast())) }
        #expect(throws: PairingLink.Failure.unknownRelay) { try PairingLink(text(bytes + [0])) }
    }

    @Test func linkPrintsNothing() throws {
        let link = PairingLink(mac: mac, secret: secret, relay: "relay.drakkar.run")
        var dumped = ""
        dump(link, to: &dumped)
        for shown in ["\(link)", String(reflecting: link), dumped, String(describing: Optional(link)), "\([link])"] {
            #expect(!shown.contains("ffff") && !shown.contains("_____") && !shown.contains("255"))
        }
    }
}

struct PlainLineTests {
    @Test func nameIsOneShortLineThatShowsAllItHolds() {
        let names: [(String, String)] = [
            ("iPhone 17", "iPhone 17"), ("  Mac\n\tmini \r\n", "Mac mini"), ("a\u{2028}b\u{85}c", "a b c"),
            ("a\u{0}b\u{1B}[31m", "a\u{2400}b\u{241B}[31m"), ("Mac\u{202E}cod\u{200B}", "Mac\u{FFFD}cod\u{FFFD}"),
            ("", ""), (String(repeating: "x", count: 500), String(repeating: "x", count: 64)),
        ]
        for (name, shown) in names { #expect(PlainLine(name).text == shown) }
        let marks = PlainLine("a" + String(repeating: "\u{301}", count: 100_000)).text
        #expect(marks.utf8.count <= 256)
    }

    @Test func nameFromTheWireIsMadePlainToo() throws {
        let line = try JSONDecoder().decode(PlainLine.self, from: Data(#""two\nlines""#.utf8))
        #expect(line.text == "two lines")
    }
}
