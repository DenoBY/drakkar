import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension HostEngine {
    /// Starts following what the engine's parts tell it, once every part is in place.
    nonisolated func startFollowing(_ parts: EngineAssembly) {
        let (given, folders, machine) = (parts.given, parts.folders, parts.machine)
        let watcher = given.platform.watcher
        if let automations = given.automations.parts, let watcher {
            followAutomationFiles(automations, watcher: watcher)
        }
        EngineConnections.followCalls(for: self, watcher: watcher)
        EngineConnections.followFile(for: self, watcher: watcher)
        EngineConnections.followSignIns(of: given.replica, for: self, watcher: watcher)
        EngineConnections.removeLeftValues(for: self)
        let (listNews, forgottenPanes, toldTurns) = (folders.listNews, folders.forgottenPanes, machine.toldTurns)
        background.follow { [weak self] in
            for await news in listNews {
                await self?.publish(news)
            }
        }
        let sessions = launches.sessions
        background.follow { [weak self] in
            await self?.isolated { await $0.idleEnds.restore(on: $0) }
            // Sessions of Inbox items an earlier daemon started and nobody forgot: their files go after a day.
            sessions.removeLeftFiles(besides: await self?.isolated { $0.idleEnds.kept } ?? [])
            for await agentID in forgottenPanes {
                self?.queueForget(agent: agentID)
                sessions.removeFiles(ofAgent: agentID)
                await self?.isolated { $0.creations.forgetStartedAgent(agentID, on: $0) }
            }
        }
        background.follow { [weak self] in
            for await told in toldTurns {
                guard let self else {
                    told.queued()
                    continue
                }
                queueTold(told)
            }
        }
        background.run { [weak self] in await self?.setupsChanged() }
        EngineWork.follow(told: machine.toldWork, creations: folders.creationNews, for: self)
        machine.workSource.follow { [weak self] project in
            await self?.isolated { $0.work.status(ofProject: project) } ?? []
        }
        machine.engineLink.follow { [weak self] in self }
        followDevices(parts)
        if let pastes = given.platform.terminals.pastes {
            background.follow {
                repeat { pastes.removeUnused() } while (try? await Task.sleep(for: .seconds(24 * 3600))) != nil
            }
        }
    }

    private nonisolated func followDevices(_ assembly: EngineAssembly) {
        let (given, machine) = (assembly.given, assembly.machine)
        guard let parts = given.devices else { return }
        let source: any DevicePairSource =
            switch parts.pairs {
            case .own, .trusted: machine.ownDevicePairs
            case .given(let source): source
            }
        let links = DeviceLinks(
            source: source,
            proxy: parts.proxy,
            network: given.platform.relay,
            seams: given.seams.devices.naming(given.identity.build),
            background: background,
            log: log,
            engine: machine.engineLink.narrowed { $0 }
        )
        background.follow { await links.follow() }
        switch parts.pairs {
        case .own: DeviceRegistry.follow(for: self)
        case .trusted(let files): ServerDevices.follow(files, for: self, watcher: given.platform.watcher)
        case .given: break
        }
    }

    /// The folders the list of `project` follows, by their real paths, and how deep.
    func followedFolders(of project: URL) async -> [String: WatchDepth] {
        await lists.followedFolders(of: project)
    }

    /// Tells the subscribers of `workspaces` that a workspace of a project came, changed or went.
    private func publish(_ news: WorkspaceLists.News) {
        // A workspace that came or went may be a child that holds its agent.
        if news.kind == .removed {
            work.forgetSetup(of: news.event.workspace)
            creations.forgetWaitingSetup(at: news.event.workspace, on: self)
        }
        work.scheduleCount(on: self)
        let key = news.event.workspace.path(percentEncoded: false)
        publish(.workspaceListed(news.kind, news.event), key: key)
    }
}
