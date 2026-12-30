import DrakkarLocalFiles
import DrakkarModel
import DrakkarProtocol

struct PushesFile: StateFileContent {
    static let name = "pushes.json"

    enum Versions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }

    var devices: [String: PushDesk.Device] = [:]
}
