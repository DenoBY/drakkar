/// Posts the banners of the background program, apart so tests and an unbundled binary post none.
package protocol AutomationBanners: Sendable {
    func post(_ banner: BannerNotification) async
}

/// ``AutomationBanners`` on the app's notifier: the same bundle id, so a click opens the app.
package struct NotifierAutomationBanners: AutomationBanners {
    private let notifier: any Notifier

    /// Creates the banners.
    ///
    /// - Parameter notifier: Posts them; permission is the app's to ask for, never a program's in the background.
    package init(notifier: any Notifier) {
        self.notifier = notifier
    }

    package func post(_ banner: BannerNotification) async {
        await notifier.post(banner)
    }
}

/// ``AutomationBanners`` for a process that cannot post any, such as one outside a `.app`.
package struct SilentAutomationBanners: AutomationBanners {
    package init() {}

    package func post(_ banner: BannerNotification) async {}
}
