---
name: cpu
description: CPU busy as a float 0–1 over a ~1s sample (1.00 = all cores busy). Use for a quick numeric reading or threshold check on macOS; use system-stats to diagnose problems.
allowed-tools: Bash(*/metric.sh:*)
---
!`"${CLAUDE_SKILL_DIR}/../system-stats/scripts/metric.sh" cpu`

Reply with only the value above, nothing else. If it is an error line, reply with that line.
