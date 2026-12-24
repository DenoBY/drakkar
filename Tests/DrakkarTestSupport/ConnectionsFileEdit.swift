import DrakkarModel
import Foundation

/// An edit of `connections.json` in `folder` besides Drakkar, by hand or with an agent's own file tools: `connection`
/// comes in, or takes the place of the one of its name.
package func editConnectionsFile(in folder: URL, _ connection: Connection) throws {
    let file = folder.appending(path: "connections.json")
    let read = try? JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: file))
    var json = read?.objectValue ?? ["version": 2]
    var connections = json["connections"]?.arrayValue ?? []
    let edited = try JSONValue(encoding: connection)
    if let index = connections.firstIndex(where: { $0["name"]?.stringValue == connection.name }) {
        connections[index] = edited
    } else {
        connections.append(edited)
    }
    json["connections"] = .array(connections)
    try JSONEncoder().encode(JSONValue.object(json)).write(to: file)
}
