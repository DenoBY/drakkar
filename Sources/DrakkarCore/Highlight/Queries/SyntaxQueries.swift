/// Tree-sitter queries that map each grammar onto ``SyntaxRole``s.
///
/// Drakkar's own, not the grammars': the roles are fewer than tree-sitter's usual captures, and a
/// function counts only where it is defined. A capture is named after the role it paints —
/// `@keyword`, `@function`, `@string`, `@number`, `@self`, `@parameter`, `@magic`, `@comment` — or
/// `@plain` for code inside a string, which goes back to plain before its own captures paint it.
/// Captures starting with `_` are read only by predicates. Inner nodes paint over outer ones; of two
/// captures of one node the earlier pattern wins.
///
/// Injection queries name the embedded language in `injection.language` (a fence tag) and capture
/// its text as `@injection.content`; `injection.combined` parses all matches of a pattern as one
/// document, `injection.include-children` keeps the content's named children in it. Both take a
/// value, `"true"`: a `#set!` with one argument fails its whole match.
enum SyntaxQueries {}
