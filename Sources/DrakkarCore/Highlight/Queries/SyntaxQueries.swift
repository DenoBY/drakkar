/// Tree-sitter queries that map each grammar onto ``SyntaxRole``s.
///
/// Drakkar's own, not the grammars': the roles follow Darcula, which leaves plain much of what the
/// grammars' queries colour, calls among it. A call is a function in PHP and JavaScript, italic when
/// static; in Go a package's function and a built-in have roles of their own and a method is plain;
/// elsewhere a call is plain, italic when static in Java.
///
/// A capture is named after the role it paints, its ``SyntaxRole/name`` — `@keyword`, `@self`,
/// `@doc-tag` — with styles to add after it: `@variable.italic`, `@text.bold` (``SyntaxRole/text``
/// keeps the text's colour). `@plain` is for code inside a string, which goes back to plain before
/// its own captures paint it. Captures starting with `_` are read only by predicates; any other name
/// paints nothing. Inner nodes paint over outer ones, role and style; inside a doc comment the inner
/// node keeps the comment's style as well as its own. Of two captures of one node the earlier pattern
/// wins.
///
/// Injection queries name the embedded language in `injection.language` (a fence tag or a language
/// only injections use) and capture its text as `@injection.content`; `injection.include-children`
/// keeps the content's named children in it. It takes a value, `"true"`: a `#set!` with one argument
/// fails its whole match. A language's combined injections are a query of their own, each pattern's
/// matches parsed as one document: it is read over the whole tree, the others only near an edit.
enum SyntaxQueries {}
