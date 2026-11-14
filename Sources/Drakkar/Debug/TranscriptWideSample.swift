#if DEBUG
import DrakkarModel
import Foundation

/// Answers with tables and code wider than a narrow window: `DRAKKAR_TRANSCRIPT=wide`.
enum TranscriptWideSample {
    static var items: [TranscriptItem] {
        [
            .prompt(text: "Почему вкладка с сессией открывается так долго?", date: date(minute: 2)),
            .answer(
                markdown: """
                    Сравнил три способа открыть сессию:

                    | Способ | Что происходит |
                    |---|---|
                    | `claude --resume` | Claude Code заново читает весь транскрипт с диска, разбирает каждую строку и восстанавливает контекст, поэтому на сессии в несколько мегабайт открытие занимает десятки секунд |
                    | Новая сессия | Открывается сразу, но контекст прошлой работы теряется, и агенту приходится заново изучать проект |
                    | Форк | Как `--resume`, но пишет в новый файл |

                    Короткая таблица остаётся как есть:

                    | Ключ | Значение |
                    |---|---|
                    | id | 42 |
                    """
            ),
            .prompt(
                text: "Why does this fail?",
                date: date(minute: 4),
                pastes: [
                    "error: cannot find 'TranscriptText' in scope\n  435 | #expect(prompt == x)\nerror: fatalError",
                    "second pasted block\nwith two lines",
                ]
            ),
            .toolCall(
                ToolCall(
                    id: "t1",
                    name: "Bash",
                    argument: "swift test",
                    output: "Test run passed\n12 tests\nok\ndone\nbye",
                    state: .succeeded
                )
            ),
            .prompt(text: "Покажи изменения по файлам.", date: date(minute: 5)),
            .answer(
                markdown: """
                    | Файл | Строк | Добавлено | Удалено | Автор | Ветка | Статус | Комментарий |
                    |---|---|---|---|---|---|---|---|
                    | Sources/DrakkarUI/Transcript/TranscriptLayout.swift | 412 | 180 | 35 | agent | worktree-tables | изменён | раскладка таблиц по ширине |
                    | Sources/DrakkarUI/Transcript/TranscriptTable.swift | 150 | 150 | 0 | agent | worktree-tables | новый | ширины колонок |
                    | Sources/DrakkarUI/Transcript/TranscriptCanvas.swift | 520 | 140 | 40 | agent | worktree-tables | изменён | прокрутка вбок, файл переименован не был |
                    """
            ),
            .prompt(text: "А код?", date: date(minute: 9)),
            .answer(
                markdown: """
                    Длинные строки кода не переносятся:

                    ```swift
                    let widths = TranscriptTable.columnWidths(natural: table.natural, minimum: table.longestWord, available: columns - table.chrome)
                    let rows = table.cells.map { cells in zip(cells, widths).map { TranscriptWrap.rows($0.text, first: $1, rest: $1) } }
                    return rows
                    ```

                    Под блоком — полоса прокрутки.
                    """
            ),
        ]
    }

    private static func date(minute: Int) -> Date? {
        Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 13, hour: 16, minute: minute))
    }
}
#endif
