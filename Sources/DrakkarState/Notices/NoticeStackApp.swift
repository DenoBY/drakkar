@MainActor
package protocol NoticeStackApp: AnyObject {
    var noticeCenter: NoticeCenter { get }
}

extension AppStore: NoticeStackApp {}
