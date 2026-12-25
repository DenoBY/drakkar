---
kind: tool-check
title: Только план во время планирования
enabled: true
set: planning
about: Пока у сессии стоит своя отметка планирования (.git/drakkar-planning-<сессия>), не пускает её правки ни в какой файл, кроме файла плана; другие сессии не трогает
timing: before
tools: Edit, Write, NotebookEdit
action: command
time-limit: 10
---

input=$(cat)
cwd=$(printf '%s' "$input" | jq -r '.cwd // empty')
[ -n "$cwd" ] || cwd=$(pwd)
session=$(printf '%s' "$input" | jq -r '.session_id // empty')
[ -n "$session" ] || exit 0
gitdir=$(git -C "$cwd" rev-parse --absolute-git-dir 2>/dev/null) || exit 0
# Each planning session has its own marker, so another session in the same repository edits freely.
marker="$gitdir/drakkar-planning-$session"
[ -f "$marker" ] || exit 0
plan=$(head -n 1 "$marker")
target=$(printf '%s' "$input" | jq -r '.tool_input.file_path // .tool_input.notebook_path // empty')
[ -n "$plan" ] && [ "$target" = "$plan" ] && exit 0
printf 'Идёт планирование (скилл drakkar:plan): правь только файл плана %s. Код — после утверждения плана. Пользователь бросил план или просит сделать без него — удали отметку (rm %s) и продолжай.\n' "$plan" "$marker"
exit 1
