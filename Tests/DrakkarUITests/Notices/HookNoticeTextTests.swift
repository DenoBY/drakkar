import Testing

@testable import DrakkarUI

@MainActor
@Suite("Hook server notice texts")
struct HookNoticeTextTests {
    @Test("claude can’t use Drakkar’s tools names the Claude Code version, or this Claude Code without one")
    func toolsUnreachableDetail() {
        #expect(
            NoticePresenter.toolsUnreachableDetail(agent: .claude, version: "2.1.310")
                == "Claude Code 2.1.310 stopped filling in Drakkar’s settings for its tools. "
                + "Agents can’t create or merge workspaces until Drakkar is updated."
        )
        #expect(
            NoticePresenter.toolsUnreachableDetail(agent: .claude, version: nil)
                == "This Claude Code stopped filling in Drakkar’s settings for its tools. "
                + "Agents can’t create or merge workspaces until Drakkar is updated."
        )
    }
}
