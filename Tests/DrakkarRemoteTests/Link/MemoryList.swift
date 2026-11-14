import DrakkarCore
import DrakkarModel
import DrakkarServices

/// The list of machines in memory.
actor MemoryList: MachineListStore {
    var list: MachineList

    init(_ list: MachineList) {
        self.list = list
    }

    func load() -> MachineList { list }
    func save(_ list: MachineList) { self.list = list }
}
