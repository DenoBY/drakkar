import DrakkarModel
import Testing

struct RepositoryAddressTests {
    @Test(arguments: [
        "git@github.com:Owner/Repo.git", "https://github.com/owner/repo", "https://github.com/owner/repo.git/",
        "https://me:secret-token@GitHub.com/owner/repo.git", "ssh://git@ssh.github.com:443/owner/repo.git",
        "git@ssh.github.com:443/owner/repo.git", "ssh://git@github.com:22//owner/repo",
    ])
    func oneRepositoryHasOneAddressWhateverItsOrigin(origin: String) {
        #expect(RepositoryAddress(origin: origin)?.rawValue == "github.com/owner/repo")
    }

    @Test func anotherHostingKeepsItsPortAndCase() {
        #expect(
            RepositoryAddress(origin: "ssh://git@git.home.lan:2222/Team/App.git")?.rawValue
                == "git.home.lan:2222/Team/App"
        )
        #expect(RepositoryAddress(origin: "git@git.home.lan:Team/App.git")?.rawValue == "git.home.lan/Team/App")
    }

    @Test(arguments: [
        "/srv/repos/x.git", "file:///srv/repos/x.git", "../x", "", "https://github.com/", "git@host:",
        "user:token@github.com/o/r", "ext::ssh -i /k git@host %S /o/r",
    ])
    func pathOfAMachineIsNoAddress(origin: String) {
        #expect(RepositoryAddress(origin: origin) == nil)
    }
}
