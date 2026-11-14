import DrakkarHost
import DrakkarModel
import DrakkarProtocol

// What the executable links is the point, not what it does: Scripts/check_shared_linux.sh reads its autolink
// entries and size.
_ = GitParser.status("# branch.head main\n")
if let json = try? RPCCoding.encode(RPCNotification(method: "probe", params: JSONValue.null)) {
    _ = Frame.rpc(json).encoded
}
_ = HostEngine.Identity(hostId: HostID(rawValue: "probe"), build: "probe")
