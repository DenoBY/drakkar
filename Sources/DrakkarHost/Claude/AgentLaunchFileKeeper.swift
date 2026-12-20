import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The files the agents a host launches start with, and what writes them again when the variables of their settings
/// change.
actor AgentLaunchFileKeeper {
    private struct Source {
        /// The files written last.
        var files: AgentLaunchFiles
        /// Writes ``files`` again when the variables their settings carry change; `nil` for files given as they are.
        var writer: AgentFilesWriter?
        /// The variables ``files`` carry in their settings.
        var environment: [String: String] = [:]
    }

    private var sources: [AgentKind: Source] = [:]
    private let log: DrakkarLog

    init(log: DrakkarLog) {
        self.log = log
    }

    /// Keeps `files` as they are for the agent of `kind`.
    func use(_ files: AgentLaunchFiles, for kind: AgentKind) {
        sources[kind] = Source(files: files)
    }

    /// Writes the files of the agent of `kind` by `write` with the variables `environment`, and keeps `write` to write
    /// them again.
    ///
    /// - Throws: ``AgentFileFailure`` when the settings file cannot be written.
    func use(
        writing write: @escaping AgentFilesWriter,
        environment: [String: String],
        for kind: AgentKind
    ) throws(AgentFileFailure) {
        sources[kind] = Source(files: try write(environment), writer: write, environment: environment)
    }

    /// Whether the agent of `kind` has files to start with.
    func has(_ kind: AgentKind) -> Bool {
        sources[kind] != nil
    }

    /// The files of the agent of `kind` with the variables `environment` of its settings now, written again when they
    /// changed since: a proxy given to another machine of the same home, which shares its secrets, too.
    ///
    /// - Throws: `refused(.notOnThisMachine)` for an agent without files; `internal` when they cannot be written: the
    ///   files before would start the agent with the proxy before.
    func current(of kind: AgentKind, environment: [String: String]) throws(HostError) -> AgentLaunchFiles {
        guard let source = sources[kind] else { throw .refused(.notOnThisMachine) }
        guard let write = source.writer, environment != source.environment else { return source.files }
        do {
            let written = try write(environment)
            sources[kind] = Source(files: written, writer: write, environment: environment)
            return written
        } catch {
            log.error("The agents' settings file cannot be written", detail: error.path)
            throw .internal
        }
    }
}
