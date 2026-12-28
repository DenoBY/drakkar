import DrakkarModel

struct DeviceLinks: Sendable {
    private struct Open {
        let pair: DevicePair
        let task: Task<Void, Never>
    }

    let parts: DeviceParts
    let network: any RelayNetwork
    let seams: DeviceLinkSeams
    let background: TaskBag
    let log: DrakkarLog
    let engine: EngineReach<any DevicesEngine>

    func follow() async {
        var open: [HostEngine.DeviceID: Open] = [:]
        for await pairs in parts.pairs.pairs() {
            let wanted = Dictionary(pairs.map { ($0.device, $0) }) { _, last in last }
            let gone = open.filter { wanted[$0.key] != $0.value.pair }
            for link in gone.values { link.task.cancel() }
            for (device, link) in gone {
                // Only then can no channel of the device reach the engine any more.
                await link.task.value
                await (try? engine())?.disconnect(device)
                open[device] = nil
            }
            for (device, pair) in wanted where open[device] == nil {
                let link = DeviceLink(
                    pair: pair,
                    parts: parts,
                    network: network,
                    seams: seams,
                    log: log,
                    engine: engine
                )
                open[device] = background.follow { await link.run() }.map { Open(pair: pair, task: $0) }
            }
        }
    }
}
