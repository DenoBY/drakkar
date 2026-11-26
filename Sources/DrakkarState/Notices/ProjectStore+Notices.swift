import DrakkarCore
import Foundation

extension ProjectNotice {
    /// The switches in Settings that tell about it; `nil` for a reply to the user's own action, which always shows.
    var category: NoticeCategory? {
        switch self {
        case .removedMerged, .removedCopies: .projectChanged
        case .gitInitialized, .failure, .done, .fetchFailed: .gitReview
        case .fileRename, .filesSent, .ignoreAdded, .operationStopped: nil
        }
    }
}

extension ProjectStore {
    /// Posts an outcome of this project to the notice center, in the window that shows the project.
    ///
    /// A member of a folder of several repositories has no window: it posts nothing, and tells what matters
    /// through its folder's store.
    func post(_ content: NoticeContent, category: NoticeCategory?) {
        guard owner == nil, let app else { return }
        app.noticeCenter.post(content, category: category, from: noticeSource, in: app.projectNoticeWindow(of: self))
    }

    /// Runs `body` with the outcomes of this project held: what it leaves in ``notice`` and
    /// ``agentFilesCarry`` is shown once it ends, and only what changed meanwhile.
    ///
    /// For work that rewrites an outcome across an `await`, so the notice center never gets the first take.
    func holdingNotices<Result>(_ body: () async -> Result) async -> Result {
        noticeRelay.hold()
        carryRelay.hold()
        let result = await body()
        noticeRelay.release()
        carryRelay.release()
        return result
    }

    /// Takes the latest carry of agent files into another outcome, such as the merged notice that counts
    /// them: it is not shown on its own.
    func takeAgentFilesCarry() {
        carryRelay.discard()
        agentFilesCarry = nil
    }
}

extension ReviewStore {
    /// Runs `body` with Review's outcomes held: what it leaves in ``notice`` is shown once it ends, and only
    /// when it changed meanwhile.
    ///
    /// For work that rewrites an outcome across an `await`, such as a merge whose Delete's notice becomes the
    /// merged one, so the notice center never gets the first take.
    func holdingNotices<Result>(_ body: () async -> Result) async -> Result {
        noticeRelay.hold()
        let result = await body()
        noticeRelay.release()
        return result
    }
}
