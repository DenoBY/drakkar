import DrakkarHost
import DrakkarModel
import DrakkarTestSupport
import Foundation

/// The disk of the machine a host under test runs on, where a test makes the files the host works on and reads
/// what it did: this machine's for the host in this process and for this Linux machine, a container's otherwise.
///
/// Its paths are the machine's: they are what the test gives the host.
protocol TestDisk: Sendable {
    /// Makes a new empty folder in the machine's temporary folder.
    ///
    /// - Returns: The folder, its path with every link resolved, as git prints it.
    func makeFolder(named prefix: String) async throws -> URL

    /// Writes each file, making the folders it needs; one call however many there are.
    func write(_ files: [(file: URL, data: Data)]) async throws

    /// Adds `text` at the end of the file, as an agent appends to its transcript.
    func append(_ text: String, to file: URL) async throws

    /// What the file holds.
    func read(_ file: URL) async throws -> Data

    /// The size of the file, `nil` when there is none.
    func size(of file: URL) async throws -> Int?

    /// Makes `folder` and the folders it needs.
    func makeFolders(_ folder: URL) async throws

    /// Moves an item.
    func move(_ item: URL, to destination: URL) async throws

    /// Removes an item and what it holds.
    func remove(_ item: URL) async throws

    /// Makes the file executable.
    func makeExecutable(_ file: URL) async throws

    /// Makes a symbolic link at `link` to `destination`, which need not exist.
    func makeLink(at link: URL, to destination: URL) async throws

    /// Runs `arguments` in `folder` as the host runs its programs, with a git identity of the tests'.
    func run(_ arguments: [String], in folder: URL) async throws -> ProgramResult
}

extension TestDisk {
    /// Writes `text` to `file`.
    func write(_ text: String, to file: URL) async throws {
        try await write([(file, Data(text.utf8))])
    }

    /// Whether there is an item at `item`.
    func exists(_ item: URL) async throws -> Bool {
        try await run(["test", "-e", item.path(percentEncoded: false)], in: URL(filePath: "/")).status == 0
    }
}

/// This machine's disk.
struct LocalDisk: TestDisk {
    func makeFolder(named prefix: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.resolvingSymlinksInPath()
    }

    func write(_ files: [(file: URL, data: Data)]) throws {
        for (file, data) in files {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: file)
        }
    }

    func append(_ text: String, to file: URL) throws {
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }

    func read(_ file: URL) throws -> Data {
        try Data(contentsOf: file)
    }

    func size(of file: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false)))?[.size] as? Int
    }

    func makeFolders(_ folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func move(_ item: URL, to destination: URL) throws {
        try FileManager.default.moveItem(at: item, to: destination)
    }

    func remove(_ item: URL) throws {
        try FileManager.default.removeItem(at: item)
    }

    /// Writes the file anew in the start's turn: a child that got the descriptor of its first write would keep it
    /// from running.
    func makeExecutable(_ file: URL) throws {
        try ProcessStarts.writeProgram(String(contentsOf: file, encoding: .utf8), to: file)
    }

    func makeLink(at link: URL, to destination: URL) throws {
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: destination)
    }

    func run(_ arguments: [String], in folder: URL) async throws -> ProgramResult {
        guard let program = arguments.first else { return ProgramResult(status: 0, output: "", errors: "") }
        let result = try await TestProcesses().run(
            ProcessRequest(executable: program, arguments: Array(arguments.dropFirst()), currentDirectory: folder)
        )
        return ProgramResult(status: result.status, output: result.stdoutText, errors: result.stderrText)
    }
}

/// The disk of a Linux machine the tests reach by a shell, a container on this Mac: each call runs one shell
/// command line there, as the machine's user, what it writes carried on its stdin.
struct MachineDisk: TestDisk {
    let machine: LinuxMachine

    /// `text` as one word of a shell command line.
    static func quoted(_ text: String) -> String {
        "'" + text.replacing("'", with: #"'\''"#) + "'"
    }

    private static func quoted(_ item: URL) -> String {
        quoted(item.path(percentEncoded: false))
    }

    /// Runs `script` with `sh`, fed on its stdin.
    ///
    /// - Throws: `FixtureError` when it fails.
    @discardableResult
    private func check(_ script: String) async throws -> String {
        let result = try await runToEnd(
            machine.shell + ["sh -s"],
            environment: machine.environment,
            input: Data(script.utf8)
        )
        guard result.status == 0 else {
            throw FixtureError(
                description: "On \(machine): \(script.prefix(200)) exited \(result.status): \(result.errors)"
            )
        }
        return result.output
    }

    func makeFolder(named prefix: String) async throws -> URL {
        let path = "/tmp/\(prefix)-\(UUID().uuidString)"
        try await check("set -e\nmkdir -p \(Self.quoted(path))\n")
        return URL(filePath: path, directoryHint: .isDirectory)
    }

    func write(_ files: [(file: URL, data: Data)]) async throws {
        let folders = Set(files.map { Self.quoted($0.file.deletingLastPathComponent()) })
        var script = "set -e\n"
        for folder in folders.sorted() { script += "mkdir -p \(folder)\n" }
        for (file, data) in files {
            // `printf` is the shell's own: thousands of files take one process. Bytes a shell word cannot hold go
            // as base64.
            if let text = String(data: data, encoding: .utf8), !text.contains("\0") {
                script += "printf '%s' \(Self.quoted(text)) >\(Self.quoted(file))\n"
            } else {
                script += "printf '%s' '\(data.base64EncodedString())' | base64 -d >\(Self.quoted(file))\n"
            }
        }
        try await check(script)
    }

    func append(_ text: String, to file: URL) async throws {
        try await check("printf '%s' \(Self.quoted(text)) >>\(Self.quoted(file))\n")
    }

    func read(_ file: URL) async throws -> Data {
        let encoded = try await check("set -e\nbase64 \(Self.quoted(file))\n")
        guard let data = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters) else {
            throw FixtureError(description: "On \(machine): \(file.path) did not come as base64.")
        }
        return data
    }

    func size(of file: URL) async throws -> Int? {
        let line = "if [ -f \(Self.quoted(file)) ]; then wc -c <\(Self.quoted(file)); fi\n"
        return Int(try await check(line).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func makeFolders(_ folder: URL) async throws {
        try await check("mkdir -p \(Self.quoted(folder))\n")
    }

    func move(_ item: URL, to destination: URL) async throws {
        try await check("mv \(Self.quoted(item)) \(Self.quoted(destination))\n")
    }

    func remove(_ item: URL) async throws {
        try await check("rm -rf \(Self.quoted(item))\n")
    }

    func makeExecutable(_ file: URL) async throws {
        try await check("chmod 755 \(Self.quoted(file))\n")
    }

    func makeLink(at link: URL, to destination: URL) async throws {
        try await check("ln -s \(Self.quoted(destination)) \(Self.quoted(link))\n")
    }

    func run(_ arguments: [String], in folder: URL) async throws -> ProgramResult {
        let line = "cd \(Self.quoted(folder)) && exec " + arguments.map(Self.quoted).joined(separator: " ")
        return try await machine.run(line)
    }
}
