/// Tree-sitter queries that map each grammar onto ``SyntaxRole``s.
///
/// Drakkar's own, not the grammars': the roles are fewer than tree-sitter's usual captures, and a
/// function counts only where it is defined. A capture is named after the role it paints, its
/// ``SyntaxRole/name`` — `@keyword`, `@self`, `@doc-tag` — with styles to add after it:
/// `@variable.italic`, `@text.bold` (``SyntaxRole/text`` keeps the text's colour). `@plain` is for
/// code inside a string, which goes back to plain before its own captures paint it. Captures
/// starting with `_` are read only by predicates; any other name paints nothing. Inner nodes paint
/// over outer ones, role and style; inside a doc comment the inner node keeps the comment's style
/// as well as its own. Of two captures of one node the earlier pattern wins.
///
/// Injection queries name the embedded language in `injection.language` (a fence tag or a language
/// only injections use) and capture its text as `@injection.content`; `injection.include-children`
/// keeps the content's named children in it. It takes a value, `"true"`: a `#set!` with one argument
/// fails its whole match. A language's combined injections are a query of their own, each pattern's
/// matches parsed as one document: it is read over the whole tree, the others only near an edit.
enum SyntaxQueries {}
