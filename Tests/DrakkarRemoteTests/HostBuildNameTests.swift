import Foundation
import Testing

@testable import DrakkarRemote

struct HostBuildNameTests {
    @Test func macBuildNamesAFolder() {
        let build = HostBuildName.mac(version: "0.1.0", executableDate: Date(timeIntervalSince1970: 1_731_150_000.75))
        #expect(build == "0.1.0+1731150000")
        #expect(HostBuildName.isValid(build))
        // A version with what a folder name cannot hold still gives one.
        let odd = HostBuildName.mac(version: "..1.0 beta/2", executableDate: nil)
        #expect(odd == "1.0-beta-2+0")
        #expect(HostBuildName.isValid(odd))
        #expect(
            !HostBuildName.isValid("0.0.0 1731150000") && !HostBuildName.isValid("../x") && !HostBuildName.isValid("")
        )
    }

    @Test func appTakesTheBuildItsPackageStamped() {
        let date = Date(timeIntervalSince1970: 1_731_150_000)
        let info: [String: Any] = ["CFBundleShortVersionString": "0.1.0", "DrakkarBuild": "0.1.0+0123456789ab.dirty"]
        #expect(HostBuildName.app(info: info, executableDate: date) == "0.1.0+0123456789ab.dirty")
        // swift run has no Info.plist; a stamp that cannot name a folder is not taken either.
        #expect(HostBuildName.app(info: [:], executableDate: date) == "0.0.0+1731150000")
        let broken: [String: Any] = ["CFBundleShortVersionString": "0.1.0", "DrakkarBuild": "0.1.0 x"]
        #expect(HostBuildName.app(info: broken, executableDate: date) == "0.1.0+1731150000")
    }
}
