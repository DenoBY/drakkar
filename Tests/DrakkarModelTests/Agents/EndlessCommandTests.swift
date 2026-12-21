import Testing

@testable import DrakkarModel

@Suite("Commands that never end on their own")
struct EndlessCommandTests {
    @Test(
        "Known endless commands, whatever quick steps, variables, wrappers and redirections are around them",
        arguments: [
            "caffeinate", "caffeinate -d -i -s", "caffeinate -dimsu", "/usr/bin/caffeinate -i",
            "nohup caffeinate -di > /dev/null 2>&1", "caffeinate -di &> /dev/null", "exec caffeinate -i",
            "tail -f app.log", "tail -F app.log", "tail -n 50 -f app.log", "tail -fn 50 app.log", "tail -50f app.log",
            "tail --follow=name --lines 5 app.log", "cd \"my app\" && tail -f 'logs/app 1.log'",
            "TZ=UTC tail -f app.log", "# the log\ntail -f app.log", "cd app; tail -f a.log || true",
            "watch ls", "watch -n 5 'git status | head'", "watch --interval 5 -d ls",
            "sleep infinity",
        ]
    )
    func endless(command: String) {
        #expect(EndlessCommand.matches(command))
    }

    @Test(
        "A command that ends, or may end, is not endless",
        arguments: [
            "", "swift test", "npm run dev",
            "caffeinate -t 300", "caffeinate -i -w 4242", "caffeinate -i make", "caffeinate -i $FLAGS",
            "tail app.log", "tail -n 50 app.log", "tail -n f app.log", "tail -f", "tail -f --pid=42 app.log",
            "tail -f app.log | grep -m1 ready", "timeout 60 tail -f app.log", "make && tail -f app.log",
            "caffeinate -i & make", "echo $(tail -f app.log)", "echo \"$(tail -f app.log)\"", "(tail -f app.log)",
            "if test -f app.log; then\ntail -f app.log\nfi", "cat <<EOF\ntail -f app.log\nEOF",
            "watch", "watch -g ls", "watch -n 5 --chgexit ls", "watch -n5 -e ls",
            "sleep 100000", "echo 'tail -f app.log'", "tail -f 'app.log",
        ]
    )
    func mayEnd(command: String) {
        #expect(!EndlessCommand.matches(command))
    }
}
