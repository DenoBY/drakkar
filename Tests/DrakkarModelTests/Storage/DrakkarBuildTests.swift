import DrakkarModel
import Testing

struct DrakkarBuildTests {
    @Test func versionsCompareNumberByNumber() {
        #expect(DrakkarBuild.isNewer("0.1.10", than: "0.1.9"))
        #expect(DrakkarBuild.isNewer("1.0.0", than: "0.9.9"))
        #expect(!DrakkarBuild.isNewer("0.4.0", than: "0.4.0"))
    }

    @Test(
        arguments: [
            ("0.13.0+0123456789ab", "0.12.1+ba9876543210", true),
            ("0.12.10+a", "0.12.9+b", true),
            ("0.13.0+a.dirty", "0.12.1+b", true),
            ("0.12.1+a", "0.13.0+b", false),
            ("0.12.1+b", "0.12.1+a", false),
            ("0.12.1+a", "0.12.1+a", false),
            ("0.12.1+a.next", "0.12.1+a", false),
        ]
    )
    func aBuildIsNewerByItsVersionNotItsCommit(server: String, mac: String, isNewer: Bool) {
        #expect(DrakkarBuild.newest(of: [server], newerThan: mac) == (isNewer ? server : nil))
    }

    @Test(arguments: ["0.0.0+0123456789ab", "0.0.0+1760000000", "dev", ""])
    func aBuildFromSourceComparesWithNone(local: String) {
        #expect(DrakkarBuild.newest(of: ["0.13.0+a"], newerThan: local) == nil)
        #expect(DrakkarBuild.newest(of: [local], newerThan: "0.12.1+a") == nil)
    }

    @Test func theNewestOfSeveralIsTaken() {
        let builds = ["0.12.0+a", "0.13.2+b", "0.0.0+c", "0.13.10+d", "0.12.1+e"]
        #expect(DrakkarBuild.newest(of: builds, newerThan: "0.12.1+f") == "0.13.10+d")
        #expect(DrakkarBuild.newest(of: [], newerThan: "0.12.1+f") == nil)
        #expect(NewerServer(among: builds, than: "0.12.1+f") == NewerServer(server: "0.13.10", mac: "0.12.1"))
    }
}
