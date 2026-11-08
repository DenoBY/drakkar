import DrakkarRemote
import Testing

struct SSHTargetTests {
    @Test func readsAddresses() throws {
        let alias = try SSHTarget(address: "dev-1")
        #expect(alias.host == "dev-1" && alias.user == nil && alias.port == nil)

        let full = try SSHTarget(address: " deno@build.example.com:2222 ")
        #expect(full.host == "build.example.com" && full.user == "deno" && full.port == 2222)

        let v6 = try SSHTarget(address: "root@[fe80::1]:22")
        #expect(v6.host == "fe80::1" && v6.user == "root" && v6.port == 22)

        let bareV6 = try SSHTarget(address: "fe80::1")
        #expect(bareV6.host == "fe80::1" && bareV6.port == nil)

        // The last `@` separates the user: an e-mail login keeps its own.
        let mail = try SSHTarget(address: "me@corp.com@jump")
        #expect(mail.user == "me@corp.com" && mail.host == "jump")
    }

    @Test func refusesWhatSSHWouldReadAsAnOption() {
        #expect(throws: SSHTargetError.invalidHost("-oProxyCommand=evil")) {
            try SSHTarget(address: "-oProxyCommand=evil")
        }
        #expect(throws: SSHTargetError.invalidHost("a b")) { try SSHTarget(host: "a b") }
        #expect(throws: SSHTargetError.invalidUser("-l")) { try SSHTarget(address: "-l@host") }
        #expect(throws: SSHTargetError.invalidPort("70000")) { try SSHTarget(host: "h", port: 70000) }
        #expect(throws: SSHTargetError.invalidPort("")) { try SSHTarget(address: "host:") }
        #expect(throws: SSHTargetError.invalidHost("")) { try SSHTarget(address: "user@") }
        #expect(throws: SSHTargetError.invalidIdentityFile) { try SSHTarget(host: "h", identityFile: "/k/${HOME}/id") }
    }
}
