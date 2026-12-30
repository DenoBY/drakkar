import DrakkarModel

struct DeviceLinks: Sendable {
    private struct Open {
        var pair: DevicePair
        let link: DeviceLink
        let task: Task<Void, Never>
    }

    let source: any DevicePairSource
    let proxy: ConnectionProxySource
    let network: any RelayNetwork
    let seams: DeviceLinkSeams
    let background: TaskBag
    let log: DrakkarLog
    let engine: EngineReach<any DevicesEngine>

    func follow() async {
        var open: [HostEngine.DeviceID: Open] = [:]
        for await pairs in source.pairs() {
            await (try? engine())?.sourceHasPairs(pairs.contains { $0.removal == nil })
            let wanted = Dictionary(pairs.map { ($0.device, $0) }) { _, last in last }
            let gone = open.filter { wanted[$0.key]?.keepsConnection(of: $0.value.pair) != true }
            for link in gone.values { link.task.cancel() }
            for (device, link) in gone {
                // Only then can no channel of the device reach the engine any more.
                await link.task.value
                await (try? engine())?.disconnect(device)
                open[device] = nil
            }
            for (device, pair) in wanted {
                guard let known = open[device] else {
                    open[device] = start(pair)
                    continue
                }
                await known.link.letIn(pair.servers)
                if pair.timesNamed != known.pair.timesNamed { await known.link.namedAgain() }
                open[device]?.pair = pair
            }
        }
    }

    private func start(_ pair: DevicePair) -> Open? {
        let link = DeviceLink(
            pair: pair,
            source: source,
            line: RelayLine(
                to: .pair(pair.room),
                over: network,
                proxy: proxy,
                seams: seams,
                log: log,
                engine: engine
            ),
            address: seams.address.host,
            build: seams.build,
            log: log,
            engine: engine
        )
        return background.follow { await link.run() }.map { Open(pair: pair, link: link, task: $0) }
    }
}
