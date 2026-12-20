import AppKit
import DrakkarState

/// What commands tell: a long one in a shell tab out of sight, a workspace's setup that failed.
extension NoticePresenter {
    /// What a command's notice shows: a long one's end, a failed setup; `nil` for another notice.
    func commandFace(of notice: Notice, inHistory: Bool) -> NoticeFace? {
        switch notice.content {
        case .setupFailed(let failed): setupFailedFace(failed, of: notice, inHistory: inHistory)
        case .command(let command): commandFace(command, of: notice, inHistory: inHistory)
        case .sharedFiles(let conflict): sharedFilesFace(conflict, of: notice, inHistory: inHistory)
        default: nil
        }
    }

    /// `>_ npm run build finished in 2m 14s`, or `failed` with `Exit code 1` in red, with Go to tab.
    private func commandFace(_ command: FinishedCommand, of notice: Notice, inHistory: Bool) -> NoticeFace {
        var face = NoticeFace(mark: .terminal, title: command.title)
        face.alert = command.alert
        face.links = links(goToTab(of: notice, inHistory: inHistory), of: notice, inHistory)
        return face
    }

    /// `Setup failed in fix-login`, `drakkar · npm ci exited with 1`, the last line it printed in red, with Show
    /// setup while the workspace's strip says it and Retry while its actions are live.
    private func setupFailedFace(_ failed: SetupFailedNotice, of notice: Notice, inHistory: Bool) -> NoticeFace {
        var face = NoticeFace(mark: .dot(.error), title: failed.title)
        if failed.command.isEmpty {
            face.text = failed.detail
        } else {
            face.code = failed.command
            face.text = failed.outcome
        }
        face.alert = failed.error
        // The project alone: the workspace is in the title.
        face.tab = ""
        var actions: [NoticeAction] = []
        if store.appNotices.store(failedSetupOf: failed) != nil {
            actions.append(
                open("Show setup", of: notice) { [weak self] in self?.showSetupOutput(of: failed) }
            )
        }
        actions.append(
            action("Retry", running: "Retrying…", .undo, of: notice) { [store] in
                guard let project = store.appNotices.store(failedSetupOf: failed) else { return false }
                await project.setups.runFailedSetupAgain(in: failed.path)
                return true
            }
        )
        face.links = links(actions, of: notice, inHistory)
        return face
    }

    /// The output of the setup `failed` tells, as Show output of its strip shows it, over this window.
    private func showSetupOutput(of failed: SetupFailedNotice) {
        guard let window, let project = store.appNotices.store(failedSetupOf: failed),
            case .failed(let failure) = project.setups.status(at: failed.path)
        else { return }
        RunSetupDialog.output(failure, of: .setup, workspace: failed.workspace).show(in: window)
    }
}
