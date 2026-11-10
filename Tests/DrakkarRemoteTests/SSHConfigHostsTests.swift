import Testing

@testable import DrakkarRemote

struct SSHConfigHostsTests {
    @Test func hostNamesAreTheConfigsHostsWithoutPatterns() {
        let config = """
            # servers
            Host dev-1 dev-2
                HostName 10.0.4.12
            Host *.example.net !bad
            host=jump # the jump host
            Host dev-1 "quoted"
            Match host x
              User me
            Host ?
            """
        #expect(SSHConfigHosts.names(in: config) == ["dev-1", "dev-2", "jump", "quoted"])
    }

    @Test func aConfigWithoutHostsHasNone() {
        #expect(SSHConfigHosts.names(in: "User me\nIdentityFile ~/.ssh/key\n").isEmpty)
    }
}
