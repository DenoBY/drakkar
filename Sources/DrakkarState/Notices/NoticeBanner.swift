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
        let words = self.words
        return (words.title, words.bannerDetail)
    }
}
