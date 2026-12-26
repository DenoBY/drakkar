import DrakkarModel

/// The one permission mode of version 1 was Claude's.
enum ScratchModesStep {
    static func upgraded(_ file: JSONValue) -> JSONValue {
        guard case .object(var settings) = file, case .object(var scratch)? = settings["scratch"],
            let mode = scratch.removeValue(forKey: "permissionMode")
        else { return file }
        scratch["permissionModes"] = .object(["claude": mode])
        settings["scratch"] = .object(scratch)
        return .object(settings)
    }
}
