#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The files of a line every machine shares, as one machine holds them: each file's path from the project's root
/// with its bytes' hash and its executable bit.
package struct SharedFilesVersion: Sendable, Hashable, Codable {
    /// The files by path: the SHA-256 of their bytes, `+x` after it for a file that runs as a program.
    package var files: [String: String]

    package init(files: [String: String] = [:]) {
        self.files = files
    }

    /// The version of the files a send would take.
    package init(_ sent: [SentFile]) {
        var files: [String: String] = [:]
        for file in sent { files[file.path] = file.sha256 + (file.isExecutable ? "+x" : "") }
        self.init(files: files)
    }

    /// True when the machine has none of the line's files.
    package var isEmpty: Bool { files.isEmpty }
}

/// What a machine held of a shared line when it was last in step with the others.
package struct SharedFilesBaseline: Sendable, Hashable, Codable {
    package var version: SharedFilesVersion
    /// When it was in step, in milliseconds since 1970: of two machines that did not change the line since, the one
    /// in step later holds what the others agreed on after.
    package var at: Int64

    package init(version: SharedFilesVersion, at: Int64) {
        self.version = version
        self.at = at
    }
}

/// What to do with a shared line next, as its files on the machines that answer and their baselines tell.
package enum SharedFilesStep: Sendable, Hashable {
    /// Every machine that answered holds the same files: nothing goes.
    case inStep(SharedFilesVersion)
    /// The files of the machine `source` go to each of `targets`, where they replace what is there.
    case send(source: String, targets: [String])
    /// Several machines changed the line since they were last in step, each its own way: the user chooses whose
    /// version the others get. The machines are named in the order they were given.
    case conflict([String])
}

/// Keeps the files of the lines every machine shares the same on each machine: a change on one goes to the others,
/// a change on several asks the user.
///
/// A machine's baseline is what it held when last in step: holding something else now, it changed the line there. A
/// machine without a baseline that holds files of the line, as when the line was just shared, counts as changed; one
/// without a baseline that holds none takes what the others have. A change made from something else than what an
/// unchanged machine holds meets a change it missed: the user chooses. A baseline changes only when the machine's
/// files do, so a machine that was away and changed nothing gets what the others agreed on later.
package enum SharedFilesSync {
    /// The step that brings the machines of `current` in step.
    ///
    /// - Parameters:
    ///   - current: The line's files on each machine that answered, by machine; none for a machine without them.
    ///   - baselines: What each machine held when last in step, by machine; a machine never in step has none.
    ///   - chosen: The machine whose version the user chose for a conflict; `nil` for none.
    ///   - order: The machines in the order a conflict names them; those it lacks come after, sorted.
    /// - Returns: The step.
    package static func step(
        current: [String: SharedFilesVersion],
        baselines: [String: SharedFilesBaseline],
        chosen: String? = nil,
        order: [String] = []
    ) -> SharedFilesStep {
        let machines = order.filter { current[$0] != nil } + current.keys.filter { !order.contains($0) }.sorted()
        guard let first = machines.first else { return .inStep(SharedFilesVersion()) }
        let differing = { (version: SharedFilesVersion) in machines.filter { current[$0] != version } }
        if let chosen, let version = current[chosen] {
            let targets = differing(version)
            return targets.isEmpty ? .inStep(version) : .send(source: chosen, targets: targets)
        }
        if machines.allSatisfy({ current[$0] == current[first] }) { return .inStep(current[first] ?? .init()) }
        let changed = machines.filter { machine in
            guard let version = current[machine] else { return false }
            guard let baseline = baselines[machine] else { return !version.isEmpty }
            return baseline.version != version
        }
        let versions = Set(changed.compactMap { current[$0] })
        if versions.count > 1 { return .conflict(changed) }
        // A machine that changed the line from something else than what an unchanged one holds missed a change made
        // there: both changed it.
        let unchanged = machines.filter { !changed.contains($0) }
        let overlooked = unchanged.filter { machine in
            changed.contains { baselines[$0]?.version != current[machine] }
        }
        if !overlooked.isEmpty, unchanged.contains(where: { !(current[$0]?.isEmpty ?? true) }) {
            return .conflict(machines.filter { changed.contains($0) || overlooked.contains($0) })
        }
        // One change, or the same change on several machines: it goes to the rest. No change at all, yet the
        // machines differ: one missed what the others agreed on later, which it gets now.
        let source =
            changed.first
            ?? machines.max { (baselines[$0]?.at ?? .min) < (baselines[$1]?.at ?? .min) }
            ?? first
        guard let version = current[source] else { return .inStep(.init()) }
        return .send(source: source, targets: differing(version))
    }

    /// The files `target` holds that `source` lacks: a send of `source` puts them in the Trash there.
    package static func leftOver(on target: SharedFilesVersion, by source: SharedFilesVersion) -> [String] {
        target.files.keys.filter { source.files[$0] == nil }.sorted()
    }
}
