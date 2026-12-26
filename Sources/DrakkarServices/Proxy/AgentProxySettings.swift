import DrakkarModel
import Foundation

package struct AgentProxySettings: Sendable {
    package struct Found: Sendable, Hashable {
        package var proxy: AgentProxy?
        package var exceptions: [String: String]

        package init(proxy: AgentProxy? = nil, exceptions: [String: String] = [:]) {
            self.proxy = proxy
            self.exceptions = exceptions
        }
    }

    package var file: URL
    package var read: @Sendable () async -> Found

    package init(file: URL, read: @escaping @Sendable () async -> Found) {
        self.file = file
        self.read = read
    }
}
