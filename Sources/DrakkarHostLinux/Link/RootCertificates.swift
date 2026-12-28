import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Musl)
    import Musl
#elseif canImport(Glibc)
    import Glibc
#endif

enum RootCertificates {
    /// Found by hand: swift-nio-ssl reads neither `SSL_CERT_FILE` nor every distribution's file.
    static func file(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        among known: [String] = RootCertificateFiles.known
    ) -> String? {
        ([environment[RootCertificateFiles.variable]].compactMap(\.self) + known).first(where: isUsable)
    }

    private static func isUsable(_ path: String) -> Bool {
        var status = stat()
        return stat(path, &status) == 0 && status.st_mode & S_IFMT == S_IFREG && status.st_size > 0
            && access(path, R_OK) == 0
    }
}
