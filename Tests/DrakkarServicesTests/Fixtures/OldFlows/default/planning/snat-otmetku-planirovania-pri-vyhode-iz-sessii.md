---
kind: raw-hook
title: Снять отметку планирования при выходе из сессии
enabled: true
set: planning
about: Когда сессия заканчивается, удаляет её отметку планирования (.git/drakkar-planning-<сессия>), чтобы брошенный план не оставлял запрет правок
event: SessionEnd
matcher: ""
---

{
  "type": "command",
  "command": "input=$(cat); s=$(printf \"%s\" \"$input\" | jq -r \".session_id // empty\"); d=$(printf \"%s\" \"$input\" | jq -r \".cwd // empty\"); [ -n \"$s\" ] && [ -n \"$d\" ] && g=$(git -C \"$d\" rev-parse --absolute-git-dir 2>/dev/null) && rm -f \"$g/drakkar-planning-$s\"; exit 0",
  "timeout": 10
}
