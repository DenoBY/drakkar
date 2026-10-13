import DrakkarState
import Foundation

/// `FileProbe` on `FileManager`.
struct SystemFileProbe: FileProbe {
    func kind(of url: URL) -> FileKind? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory) else {
            return nil
        }
        return isDirectory.boolValue ? .folder : .file
    }
}
