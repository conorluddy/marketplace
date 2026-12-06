---
name: ram
description: Memory used as a float 0–1 (1.00 = no free memory, per macOS's free percentage). Use for a quick numeric reading or threshold check on macOS; use system-stats to diagnose problems.
allowed-tools: Bash(*/metric.sh:*)
---
!`"${CLAUDE_SKILL_DIR}/../system-stats/scripts/metric.sh" ram`

Reply with only the value above, nothing else. If it is an error line, reply with that line.
