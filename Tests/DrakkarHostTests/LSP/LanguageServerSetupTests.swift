import Foundation
import Testing

@testable import DrakkarHost

struct LanguageServerSetupTests {
    private func setup(path: String, home: String = "/nonexistent-home") -> LanguageServerSetup {
        LanguageServerSetup(
            home: home,
            cacheFolder: "/c",
            environment: { ["PATH": path] },
            runtimePaths: ["/bin", "~/.cargo/bin"],
            processId: nil
        )
    }

    @Test("PATH drops empty and relative entries and gains the runtime folders that exist and it lacks")
    func searchPath() {
        let setup = setup(path: "/usr/bin::.:node_modules/.bin:~/bin:")
        let path = setup.searchPath(in: setup.environment())
        #expect(path == ["/usr/bin", "/bin"])
    }

    @Test("A program is found by name in the search path and by path, `~/` its home; a folder is no program")
    func programs() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "lsp-setup-\(UUID().uuidString)")
        let bin = home.appending(path: ".cargo/bin")
        try FileManager.default.createDirectory(at: bin.appending(path: "a-folder"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let server = bin.appending(path: "fake-server")
        try Data("#!/bin/sh\n".utf8).write(to: server)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: server.path)
        let setup = setup(path: "/usr/bin", home: home.path(percentEncoded: false))
        let environment = setup.environment()
        let expected = home.path(percentEncoded: false) + "/.cargo/bin/fake-server"
        #expect(setup.program(named: "fake-server", in: environment) == expected)
        #expect(setup.program(named: "~/.cargo/bin/fake-server", in: environment) == expected)
        // The first of the search path: /usr/bin/sh where /bin is a link to /usr/bin, as on Ubuntu.
        let shell = ["/usr/bin/sh", "/bin/sh"].first { FileManager.default.isExecutableFile(atPath: $0) }
        #expect(setup.program(named: "sh", in: environment) == shell)
        #expect(setup.program(named: "a-folder", in: environment) == nil)
        #expect(setup.program(named: "relative/fake-server", in: environment) == nil)
    }
}
