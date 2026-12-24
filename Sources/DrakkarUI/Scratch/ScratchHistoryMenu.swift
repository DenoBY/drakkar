import DrakkarState
import Foundation

enum ScratchHistoryMenu {
    static func entries(
        rows: [ScratchHistoryRow],
        now: Date,
        calendar: Calendar,
        server: (ScratchHistoryRow) -> MachineSummary?,
        pick: @escaping (ScratchHistoryRow) -> Void
    ) -> [MenuEntry] {
        let head = MenuEntry.header("EARLIER SESSIONS")
        guard !rows.isEmpty else {
            var none = MenuItem("No earlier sessions")
            none.isEnabled = false
            none.disabledColor = Theme.Color.textMuted
            return [head, .item(none)]
        }
        return [head]
            + rows.map { row in
                var item = MenuItem(row.title) { pick(row) }
                if let server = server(row) {
                    item.tag = server.name
                    if !server.health.isReachable {
                        item.isEnabled = false
                        item.disabledColor = Theme.Color.textMuted
                    }
                }
                item.note = SessionDates.short(row.date, now: now, calendar: calendar)
                item.titleLook.color = Theme.Color.textBody
                return .item(item)
            }
    }
}
