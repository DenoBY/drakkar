import DrakkarModel
import DrakkarServices
import Foundation

extension Notice {
    /// This notice, or the notices a burst folded in, oldest first.
    var unfolded: [Notice] {
        if case .burst(let burst) = content { burst.members } else { [self] }
    }

    /// The two lines of the macOS banner of this notice: where it comes from, then what it tells.
    var bannerLines: (title: String, body: String) {
        let place = [source.projectName, source.tabTitle].compactMap(\.self).joined(separator: " · ")
        switch content {
        // A banner has no mark, ×N or place line of its own: an agent's state and its backlog changes say theirs in
        // the banner's two lines.
        case .agent(let notice): return (notice.place, notice.body)
        case .backlog(let notice): return (place, notice.notificationBody)
        default:
            let (what, detail) = bannerWords
            let told = [what, detail].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · ")
            return place.isEmpty ? (what, detail ?? "") : (place, told)
        }
    }

    private var bannerWords: (title: String, detail: String?) {
        // One banner stands for every server: it names neither them nor the time, as the window's own does.
        if case .machine(.away(let summary)) = content {
            let banner = summary.systemNotification
            return (banner.title, banner.body)
        }
        let words = source.projectName == nil ? self.words : wordsUnderProject
        return (words.title, words.bannerDetail)
    }

    private func isFrom(_ project: URL) -> Bool {
        source.project.map(PathKey.normalized) == PathKey.normalized(project)
    }

    /// A project of a folder of several repositories keeps its name: the banner's title is the folder's.
    private var wordsUnderProject: NoticeWords {
        var words = self.words
        switch content {
        case .project(.gitInitialized): words.title = "Initialized git"
        case .flow: words.author = nil
        case .workspace(let notice) where isFrom(notice.project):
            switch notice.kind {
            case .agentSaved: words = NoticeWords("Workspaces set up")
            case .notSetUp: words.title = "Workspaces aren’t set up"
            case .undoFailed: break
            }
        case .purgeLeftover(let leftover):
            words.title = leftover.outcome.prefix(1).uppercased() + leftover.outcome.dropFirst()
        default: break
        }
        return words
    }
}
