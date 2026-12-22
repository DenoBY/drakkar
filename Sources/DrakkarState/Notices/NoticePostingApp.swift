import Foundation

@MainActor
protocol NoticePostingApp: AnyObject {
    var noticeCenter: NoticeCenter { get }
    var appNoticeWindow: NoticeWindow? { get }
}

extension AppStore: NoticePostingApp {}
