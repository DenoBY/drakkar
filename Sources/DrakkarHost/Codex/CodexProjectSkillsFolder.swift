import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

extension CodexProjectSkills {
    private static let mainFile = "SKILL.md"
    private static let settingsFile = "openai.yaml"
    private static let unreadable = Data("unreadable".utf8)

    init?(ofProject folder: String, isTrusted: Bool) {
        let skills = PathText.appending(SharedAgentFiles.skills, to: folder)
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: skills)) ?? []).sorted()
        let found = names.filter { !$0.hasPrefix(".") }.compactMap { name -> Skill? in
            let skill = PathText.appending(name, to: skills)
            let main = PathText.appending(Self.mainFile, to: skill)
            // Codex takes a link to a skill's folder, and none to its `SKILL.md`.
            guard !Self.isLink(main), let text = Self.contents(of: main) else { return nil }
            return Skill(
                folder: skill,
                text: text.lossyUTF8,
                otherFiles: isTrusted ? [] : Self.filesBesidesMain(of: skill)
            )
        }
        guard !found.isEmpty else { return nil }
        self.init(folder: skills, isTrusted: isTrusted, skills: found)
    }

    private static func filesBesidesMain(of folder: String) -> [FlowLineFile] {
        let paths = (try? FileManager.default.subpathsOfDirectory(atPath: PathKey.real(folder))) ?? []
        return paths.filter { $0 != mainFile }.map { path in
            let file = PathText.appending(path, to: folder)
            // Codex looks for skills behind a link too, which this walk does not follow.
            if isLink(file), isFolder(file) { return Self.file(PathText.appending(mainFile, to: path), Data()) }
            let isSettings = PathText.lastPart(of: path).equalsIgnoringCase(settingsFile)
            return Self.file(path, isSettings ? contents(of: file) ?? unreadable : Data())
        }
    }

    private static func file(_ path: String, _ data: Data) -> FlowLineFile {
        FlowLineFile(path: path, data: data, digest: "")
    }

    private static func contents(of path: String) -> Data? {
        guard !isFolder(path) else { return nil }
        return (try? StoredFile.read(URL(filePath: path, directoryHint: .notDirectory))) ?? nil
    }

    private static func isLink(_ path: String) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil
    }

    private static func isFolder(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }
}
