import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What moving an automation asks: which one goes, and where its project is on the machine it goes to.
package struct AutomationMovePlan: Sendable {
    /// Its folder's name on the machine it leaves.
    package var slug: String
    /// The root of its project's place on the machine it goes to; `nil` for an automation of no project, or one whose
    /// place ``clone`` makes.
    package var projectPath: String?
    /// Clones its project to the machine it goes to and answers the place's root there; `nil` when the place is there.
    package var clone: (@Sendable () async throws(HostError) -> String)?

    package init(
        slug: String,
        projectPath: String? = nil,
        clone: (@Sendable () async throws(HostError) -> String)? = nil
    ) {
        self.slug = slug
        self.projectPath = projectPath
        self.clone = clone
    }
}

/// Where a move of an automation is, as each step begins.
package enum AutomationMoveProgress: Hashable, Sendable {
    case cloning
    /// Its package is read from the machine it leaves; it carries `bytes`.
    case sending(bytes: Int)
    case importing
    case deletingOnSource
}

/// Why a move of an automation did not happen.
package enum AutomationMoveFailure: Error, Hashable, Sendable {
    /// The machine it leaves refused or failed a step, as while a run of it goes on; nothing moved.
    case source(HostError)
    /// The machine it goes to refused or failed a step; nothing moved.
    case target(HostError)
    /// The project's clone on the machine it goes to failed; nothing moved.
    case clone(HostError)
    /// The machine it left kept it, and the machine it went to kept its copy too: it is on both.
    case keptOnBoth(HostError)
    case cancelled
}

/// Moves an automation from one machine to another: clones its project when the machine it goes to lacks it, exports
/// it, imports it there and deletes it where it was by the key of what was exported.
///
/// It does not wait for a run: the machine it leaves refuses the export while one goes on, and the user moves it after.
/// Nothing is kept between runs: a move that failed left the automation where it was, and is asked again whole.
package struct AutomationMove: Sendable {
    private let source: HostAutomations
    private let target: HostAutomations

    /// Room the machine it goes to keeps free beyond the automation's files.
    static let spareBytes: Int64 = 64 << 20

    /// The room an automation whose export carries `bytes` needs on the machine it goes to, before it starts: its
    /// files laid out there, and a spare.
    package static func room(forBytes bytes: Int) -> Int64 {
        Int64(bytes) + spareBytes
    }

    /// - Parameters:
    ///   - source: The host of the machine it leaves.
    ///   - target: The host of the machine it goes to.
    package init(source: HostAutomations, target: HostAutomations) {
        self.source = source
        self.target = target
    }

    /// Runs the move.
    ///
    /// - Parameters:
    ///   - plan: What goes.
    ///   - progress: Told as each step begins.
    /// - Returns: What the machine it went to took.
    /// - Throws: `AutomationMoveFailure`; anything but `keptOnBoth` left it only where it was.
    package func run(
        _ plan: AutomationMovePlan,
        progress: @Sendable (AutomationMoveProgress) -> Void
    ) async throws(AutomationMoveFailure) -> AutomationImport {
        var projectPath = plan.projectPath
        if let clone = plan.clone {
            progress(.cloning)
            do throws(HostError) {
                projectPath = try await clone()
            } catch {
                throw .clone(error)
            }
        }
        try checkCancelled()
        let exported: AutomationExport
        do throws(HostError) {
            exported = try await source.export(plan.slug)
        } catch {
            throw .source(error)
        }
        progress(.sending(bytes: exported.package.byteCount))
        try checkCancelled()
        progress(.importing)
        let imported: AutomationImport
        do throws(HostError) {
            imported = try await target.import(exported.package, projectPath: projectPath)
        } catch {
            throw .target(error)
        }
        guard imported.key == exported.key else {
            // What came is not what went: the copy there goes, and nothing moved.
            _ = try? await target.deleteMoved(imported.slug, exported: imported.key)
            throw .target(.automationMove(.invalidPackage("the package changed on its way")))
        }
        progress(.deletingOnSource)
        do throws(HostError) {
            _ = try await source.deleteMoved(plan.slug, exported: exported.key)
        } catch {
            // The machine it left kept it: the copy there is taken back, so it stays one.
            do throws(HostError) {
                _ = try await target.deleteMoved(imported.slug, exported: imported.key)
            } catch {
                throw .keptOnBoth(error)
            }
            throw .source(error)
        }
        return imported
    }

    private func checkCancelled() throws(AutomationMoveFailure) {
        if Task.isCancelled { throw .cancelled }
    }
}
