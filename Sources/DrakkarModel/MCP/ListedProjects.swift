#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A project on the list of the window an agent's tools answer for: the agent of Scratch names one by its name or its
/// folder, and the tools name a folder by its project.
package struct ListedProject: Codable, Hashable, Sendable {
    package var name: String
    /// The project's main checkout.
    package var root: String

    package init(name: String, root: String) {
        self.name = name
        self.root = root
    }
}

/// Why a project named to a tool can't be used.
package struct ToolProjectRefusal: Error, Sendable, Hashable {
    package let message: String

    package init(message: String) {
        self.message = message
    }
}

/// Finds the projects the agents name, the same wherever the tool is answered.
package enum ListedProjects {
    /// Finds the project `reference` names among `projects`.
    ///
    /// - Parameters:
    ///   - reference: The project's name, in any case, or its folder.
    ///   - projects: The window's list, in its order.
    /// - Returns: Where the project is on the list, or the refusal to give the agent.
    package static func find(_ reference: String, among projects: [ListedProject]) -> Result<Int, ToolProjectRefusal> {
        let folder = reference.hasPrefix("/") ? PathKey.normalized(URL(filePath: reference)) : nil
        let named = projects.indices.filter { index in
            projects[index].name.equalsIgnoringCase(reference) || key(projects[index].root) == folder
        }
        guard named.count == 1 else {
            guard named.isEmpty else {
                let folders = named.map { projects[$0].root }.joined(separator: ", ")
                return .failure(ToolProjectRefusal(message: "\(reference) names several projects: \(folders)."))
            }
            return .failure(ToolProjectRefusal(message: "Drakkar has no project \(reference). \(line(of: projects))"))
        }
        return .success(named[0])
    }

    /// The names of `projects` as a sentence for the agent of Scratch.
    package static func line(of projects: [ListedProject]) -> String {
        projects.isEmpty
            ? "Drakkar's list of projects is empty."
            : "The projects: \(projects.map(\.name).joined(separator: ", "))."
    }

    /// The name the tools give the folder `path`: its project's on the list, else the folder's own.
    package static func name(of path: String, among projects: [ListedProject]) -> String {
        let folder = key(path)
        return projects.first { key($0.root) == folder }?.name ?? URL(filePath: path).lastPathComponent
    }

    private static func key(_ path: String) -> String {
        PathKey.normalized(URL(filePath: path, directoryHint: .isDirectory))
    }
}
