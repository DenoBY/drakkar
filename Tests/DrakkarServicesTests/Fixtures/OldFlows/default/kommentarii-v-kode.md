---
kind: rule
title: Code comments
enabled: true
---

- Default: write no comments. Most code needs none; an inline comment is the rare exception.
- Before writing a comment, fix the code instead: a clear name, an extracted function, a type, a constant or an enum.
- Even for a why or an edge case, first try a name: a `let`, function or type whose name says the reason (`stillTheSameProgram`). Comment only when no name can carry it.
- Write a comment only for what the code cannot say: a non-obvious why — a business rule, a constraint of an external system, a deliberate trade-off, a surprising edge case.
- Never retell the code, its steps or a test's data — in a bug fix too. No section labels like `// Validate input`, `// Save to DB`, `// Return result`. A test's name says what case it checks.
- Doc comments on public API only, for what the signature and types don't say. Exception: where the language or linter requires them (e.g. Go exported identifiers).
- Type annotations are not comments: write PHPDoc / JSDoc types (`@var`, `@param`, `@return`, generics, array shapes) only where native types can't express the type. Never duplicate what native types already say.
- Tool directives (`@phpstan-ignore`, `@ts-expect-error`, `eslint-disable`, `noqa`, `type: ignore`) target one line and one rule, and name the reason.
- A workaround names its cause, a link to the bug and when to remove it.
- Config, migrations, shell, Dockerfile, CI: a comment may explain why a value or step is there, since code can't carry that meaning.
- No history, dates, "added by", commented-out code, task or ticket numbers, plans.
- Changed code leaves no stale comment; don't add comments to code you didn't change.
