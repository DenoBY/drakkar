import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Codex starts itself in its sandbox to read and write files: by its real path, from a folder the sandbox opens.
struct CodexInstallation {
    let program: String
    let folder: String

    init(program link: String) {
        program = PathKey.real(link)
        folder = Self.folder(of: program)
    }

    private static func folder(of program: String) -> String {
        // npm keeps the program of each platform in a package of its own beside the one with the script.
        if let modules = program.firstRange(of: "/node_modules/") {
            return PathText.appending("@openai", to: String(program[..<modules.upperBound].dropLast()))
        }
        let holder = PathText.parent(of: program)
        guard PathText.lastPart(of: holder) == "bin" else { return holder }
        let package = PathText.parent(of: holder)
        let isPackage = FileManager.default.fileExists(
            atPath: PathText.appending("codex-package.json", to: package)
        )
        return isPackage ? package : program
    }
}

extension CodexRunFrame {
    static func readable(
        by codex: CodexInstallation,
        at place: AgentHeadlessPlace,
        environment: [String: String]
    ) throws(AgentHeadlessRefusal) -> [String] {
        if let project = place.project, [place.folder, place.files].contains(where: { PathKey.isWithin($0, project) }) {
            throw AgentHeadlessRefusal(
                cause: .unusableFolder,
                description: "The project's folder holds Drakkar's own data, which commands of an automation must not "
                    + "read: \(project)"
            )
        }
        return [place.folder, codex.folder]
            + (place.project.map { [$0] + ProgramReads.gitFolders(ofProject: $0) } ?? [])
            + ProgramReads.paths(environment: environment)
    }
}
