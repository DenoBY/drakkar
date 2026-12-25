---
kind: rule
title: Keep the main context clean
enabled: true
---

Hand bulky work to subagents: reading many files, edits across several files, building and running tests, long logs. If the task has independent bulky parts, give each one to its own subagent and run them in parallel. Keep only their short reports in your own context, and verify the results yourself. Do small work yourself: a short search (grep, one or two files), a few-line edit, an answer about one place. Starting an agent costs more than that.
