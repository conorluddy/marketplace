#!/usr/bin/env bash
# Print one macOS health datapoint as a float in [0, 1] where 1.00 means "full".
# Usage: metric.sh battery|battery-health|ram|swap|cpu|disk
# Prints exactly one number (2 decimals) on stdout; errors go to stderr with exit 2.
set -uo pipefail

# === PUBLIC API ===

main() {
  [[ "$(uname)" == "Darwin" ]] || fail "macOS only (uname=$(uname))"
  [[ $# -eq 1 ]] || fail "expected one metric: battery|battery-health|ram|swap|cpu|disk"
  case "$1" in
    battery)        battery_charge ;;
    battery-health) battery_health ;;
    ram)            ram_used ;;
    swap)           swap_used ;;
    cpu)            cpu_busy ;;
    disk)           disk_full ;;
    *) fail "unknown metric '$1' (expected battery|battery-health|ram|swap|cpu|disk)" ;;
  esac
}

# === METRICS ===

# 1.00 = fully charged.
battery_charge() {
  local percent; percent=$(pmset -g batt | grep -Eo '[0-9]+%' | head -1 | tr -d '%')
  [[ -n "$percent" ]] || fail "no battery found (desktop Mac?)"
  as_fraction "$percent" 100
}

# 1.00 = as good as new (Apple's "Maximum Capacity").
battery_health() {
  local percent; percent=$(system_profiler SPPowerDataType 2>/dev/null | awk -F': ' '/Maximum Capacity/{print $2; exit}' | tr -d '%')
  [[ -n "$percent" ]] || fail "battery health unavailable (desktop Mac?)"
  as_fraction "$percent" 100
}

# 1.00 = no free memory, per macOS's own "system-wide memory free percentage".
ram_used() {
  local free_percent; free_percent=$(memory_pressure 2>/dev/null | awk -F': ' '/free percentage/{print $2}' | tr -d '%')
  [[ -n "$free_percent" ]] || fail "memory_pressure returned no free percentage"
  as_fraction $((100 - free_percent)) 100
}

# 1.00 = swap file space exhausted. 0.00 when no swap is allocated.
swap_used() {
  sysctl -n vm.swapusage | awk '{ gsub(/M/, ""); total = $3; used = $6
    printf "%.2f\n", (total > 0 ? used / total : 0) }'
}

# 1.00 = every core busy, over a ~1s sample (top's first sample is since-boot, so skip it).
cpu_busy() {
  local idle_percent; idle_percent=$(top -l 2 -n 0 -s 1 | grep 'CPU usage' | tail -1 | grep -Eo '[0-9.]+% idle' | tr -d '% idle')
  [[ -n "$idle_percent" ]] || fail "could not read CPU idle from top"
  awk -v idle="$idle_percent" 'BEGIN { printf "%.2f\n", (100 - idle) / 100 }'
}

# 1.00 = data volume full. Uses container-level free space (what actually runs out on APFS).
disk_full() {
  df -k /System/Volumes/Data | awk 'NR==2 { printf "%.2f\n", 1 - $4 / $2 }'
}

# === HELPERS ===

as_fraction() { awk -v value="$1" -v whole="$2" 'BEGIN { printf "%.2f\n", value / whole }'; }
fail() { echo "error: $*" >&2; exit 2; }

main "$@"
