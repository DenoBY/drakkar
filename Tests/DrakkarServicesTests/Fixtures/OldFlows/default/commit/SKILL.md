---
kind: skill
title: Commit
enabled: true
about: Делает коммиты в формате conventional commits
name: commit
when: Когда пользователь просит закоммитить изменения или вызывает /commit (опции --lang=ru, --lang=en).
---

# Commit
Creates well-formatted commits with conventional commit messages.

## Usage
```
/commit
/commit --lang=ru
/commit --lang=en
```

## Process
1. Check staged files, commit only staged files if any exist
2. Auto-detect language from code context (comments, variable names, documentation)
3. Analyze diff for multiple logical changes
4. Suggest splitting if needed
5. Pick the scope: reuse scopes already in this repo's history (`git log --format=%s -n 200`)
6. Create commit in conventional format
7. Husky handles pre-commit hooks automatically

## Commit Format
```
<type>(<scope>): <summary>

<body>
```

- **Subject**: `<type>(<scope>): <summary>`, max 72 chars, lowercase first word, no trailing period
- **Scope**: the area of the project the change is about (`review`, `auth`, `api`, `settings`…), one word, lowercase; omit it when the change is broad: `<type>: <summary>`
- **Body** (optional): blank line after the subject, 1–4 lines wrapped at 72 chars — what changed and why, details the subject drops. Short changes need no body
- **Merges**: git's own form: `Merge branch 'feature/x'`, optional one-line body with what the branch brings

**Types:**
- `feat`: New feature
- `fix`: Bug fix
- `docs`: Documentation
- `style`: Formatting
- `refactor`: Code restructuring
- `perf`: Performance
- `test`: Tests
- `build`: Build system, packaging, dependencies
- `ci`: CI configuration
- `chore`: Tools, maintenance
- `revert`: Revert of an earlier commit

## Rules
- **English**: Imperative mood ("add" not "added")
- **Russian**: Глаголы в инфинитиве ("добавить", "исправить")
- Subject ≤ 72 chars; body lines ≤ 72 chars
- Atomic commits (single purpose)
- Split unrelated changes

## Split Criteria
Different concerns | Mixed types | File patterns | Large changes

## Options
- `--lang=ru`: Force Russian language
- `--lang=en`: Force English language
- Default: Auto-detect language from code context

## Examples

### English (default):
```
feat(auth): add user authentication system
fix(import): resolve memory leak in data processing
docs: update API documentation
```

With a body:
```
feat(review): show changed images and PDFs as pictures

Changes puts Before and After side by side with their size; Whole
file and Final show the new version, a deleted file the old one.
```

### Russian (--lang=ru):
```
feat(auth): добавить систему аутентификации пользователей
fix(import): исправить утечку памяти в обработке данных
docs: обновить документацию API
```

## Notes
- Husky handles pre-commit checks
- Only commit staged files if any exist
- Analyze diff for splitting suggestions
- **NEVER add Claude signature to commits**
- Never pass `--no-gpg-sign`: commits are signed where the repo has signing on
- **Default behavior**: Auto-detect language from comments, variable names, documentation
- Type prefixes remain in English for consistency with conventional commits standard
- Commit body should describe the problem/change directly without solution/problem labels
