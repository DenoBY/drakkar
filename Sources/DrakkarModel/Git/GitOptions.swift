/// Settings every git call of Drakkar starts with, before the subcommand: the host's git and the app's own.
package enum GitOptions {
    package static let config = [
        // Non-ASCII paths come out as they are instead of octal escapes.
        "-c", "core.quotepath=off",
        // Foundation passes arguments decomposed (`й` as `и` and a combining breve), and git composes
        // them back only with this on: without it, which a repository made elsewhere or a folder outside
        // git may lack, a search for `й` finds nothing and a branch or message keeps the decomposed bytes.
        "-c", "core.precomposeunicode=true",
    ]
}
