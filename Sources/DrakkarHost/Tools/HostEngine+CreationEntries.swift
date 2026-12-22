import DrakkarProtocol

extension HostEngine {
    func keepMacSettings(_ settings: MacAgentSettings) {
        creations.keepMacSettings(settings, on: self)
    }
}
