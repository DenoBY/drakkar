import DrakkarModel
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// ``WorkspaceRunRecording`` of a machine: its host keeps the log, the client reads it from memory.
///
/// The log is loaded from the host once, right after this is made; what is recorded or forgotten before that wins
/// over it. Each change goes to the host as it is made, one after another in the order they were made. A host that
/// cannot be asked loses the change, told to `failed`: the log is a journal of past runs, which nothing needs to work.
package final class HostWorkspaceRunLog: WorkspaceRunRecording {
    private let cache: WorkspaceRunCache
    private let sends: Sends
    private let loading: Task<Void, Never>

    /// The changes going to the host, each after the one before.
    private final class Sends: Sendable {
        let last = Mutex<Task<Void, Never>?>(nil)
    }

    /// Reaches the machine through `client`; the calls that fail go to `failed`.
    package init(client: HostClient, failed: @escaping CallFailure) {
        let sends = Sends()
        self.sends = sends
        let cache = WorkspaceRunCache { change in
            let call = WorkspaceCall.runsChange(change: change)
            let method = RPCMethod<WorkspaceCall, Empty>(call.method, changesState: call.changesState)
            sends.last.withLock { last in
                let previous = last
                last = Task {
                    await previous?.value
                    do {
                        _ = try await client.call(method, call)
                    } catch {
                        failed(call.method, (error as? HostError) ?? .internal)
                    }
                }
            }
        }
        self.cache = cache
        // Unstructured: the log comes in while the app goes on starting.
        loading = Task {
            let call = WorkspaceCall.runsLoad
            do throws(HostError) {
                let opened = try await client.open(
                    RPCMethod<WorkspaceCall, StreamedAnswer>(call.method, changesState: call.changesState),
                    call
                )
                cache.adopt(try await StreamedAnswer.read(WorkspaceRuns.self, from: opened.stream))
            } catch {
                failed(call.method, error)
                cache.adopt(WorkspaceRuns())
            }
        }
    }

    package func record(_ run: WorkspaceCommandRun, as command: PendingWorkspaceCommands.Command, in workspace: String)
    {
        cache.record(run, as: command, in: workspace)
    }

    package func recordRemoved(_ run: RemovedWorkspaceRun, in project: String) {
        cache.recordRemoved(run, in: project)
    }

    package func forget(_ workspace: String) {
        cache.forget(workspace)
    }

    package func lastRuns(in workspace: String) -> WorkspaceLastRuns? {
        cache.lastRuns(in: workspace)
    }

    package func lastRemoved(in project: String) -> RemovedWorkspaceRun? {
        cache.lastRemoved(in: project)
    }

    /// Returns once the log came in from the host and every change made before has its answer.
    package func saved() async {
        await loading.value
        await sends.last.withLock { $0 }?.value
    }
}
