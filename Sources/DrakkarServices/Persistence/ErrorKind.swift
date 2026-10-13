import Foundation

/// The part of an error that is safe to log in public: domain and code, never the message.
///
/// Messages and user info of file errors carry paths, which are user data.
enum ErrorKind {
    /// `NSCocoaErrorDomain 260`, `DrakkarServices.PersistenceError 0`.
    static func of(_ error: any Error) -> String {
        let error = error as NSError
        return "\(error.domain) \(error.code)"
    }
}
