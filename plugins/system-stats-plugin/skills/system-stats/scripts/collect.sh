#!/usr/bin/env bash
# Snapshot macOS system health as compact `key: value` lines grouped by section.
# Usage: collect.sh [battery|memory|cpu|disk|thermal|processes|network|all]...
# No sudo, no network calls. Takes ~2s (top needs two samples for real CPU %).
set -uo pipefail

# === PUBLIC API ===

main() {
  [[ "$(uname)" == "Darwin" ]] || { echo "error: macOS only (uname=$(uname))" >&2; exit 2; }
  local sections=("$@")
  [[ ${#sections[@]} -eq 0 ]] && sections=(all)
  [[ " ${sections[*]} " == *" all "* ]] && sections=(system battery memory cpu disk thermal processes network)
  for section in "${sections[@]}"; do
    case "$section" in
      system|battery|memory|cpu|disk|thermal|processes|network) echo "## $section"; "report_$section"; echo ;;
      *) echo "error: unknown section '$section' (expected battery|memory|cpu|disk|thermal|processes|network|all)" >&2; exit 2 ;;
    esac
  done
}

# === SECTIONS ===

report_system() {
  echo "model: $(sysctl -n machdep.cpu.brand_string)"
  echo "macos: $(sw_vers -productVersion) ($(sw_vers -buildVersion))"
  local boot_epoch now uptime_s
  boot_epoch=$(sysctl -n kern.boottime | sed -E 's/^\{ sec = ([0-9]+),.*/\1/')
  now=$(date +%s); uptime_s=$((now - boot_epoch))
  echo "uptime: $((uptime_s / 86400))d $(((uptime_s % 86400) / 3600))h (booted $(date -r "$boot_epoch" '+%Y-%m-%d %H:%M'))"
}

report_battery() {
  local battery_ioreg
  battery_ioreg=$(ioreg -rn AppleSmartBattery 2>/dev/null)
  if [[ -z "$battery_ioreg" ]]; then echo "present: no (desktop Mac)"; return; fi
  local percent state remaining source
  percent=$(pmset -g batt | grep -Eo '[0-9]+%' | head -1)
  state=$(pmset -g batt | grep -Eo '%; [^;]+' | head -1 | sed 's/%; //')
  remaining=$(pmset -g batt | grep -Eo '[0-9]+:[0-9]+ remaining' | head -1)
  source=$(pmset -g batt | head -1 | sed -E "s/.*'(.*)'.*/\1/")
  echo "charge: ${percent:-unknown}"
  echo "state: ${state:-unknown}${remaining:+ ($remaining)}"
  echo "power_source: $source"
  local adapter_watts; adapter_watts=$(ioreg_value "$battery_ioreg" AdapterDetails | grep -Eo '"Watts"=[0-9]+' | cut -d= -f2)
  [[ -n "$adapter_watts" ]] && echo "adapter: ${adapter_watts}W"
  local cycles design raw_max temp_centi
  cycles=$(ioreg_value "$battery_ioreg" CycleCount)
  design=$(ioreg_value "$battery_ioreg" DesignCapacity)
  raw_max=$(ioreg_value "$battery_ioreg" AppleRawMaxCapacity)
  temp_centi=$(ioreg_value "$battery_ioreg" Temperature)
  echo "cycle_count: $cycles (Apple rates M-series laptops for 1000)"
  local power_profile; power_profile=$(system_profiler SPPowerDataType 2>/dev/null)
  echo "health: $(awk -F': ' '/Maximum Capacity/{print $2; exit}' <<<"$power_profile") (Apple-reported max capacity)"
  [[ -n "$design" && -n "$raw_max" ]] && echo "health_raw: $((raw_max * 100 / design))% (${raw_max}/${design} mAh, uncorrected gauge reading)"
  echo "condition: $(awk -F': ' '/Condition/{print $2; exit}' <<<"$power_profile")"
  [[ -n "$temp_centi" ]] && echo "temperature: $((temp_centi / 100))°C"
}

report_memory() {
  local total_bytes page_size
  total_bytes=$(sysctl -n hw.memsize)
  page_size=$(sysctl -n vm.pagesize)
  local vm; vm=$(vm_stat)
  local active inactive wired compressed free_pages speculative purgeable
  active=$(vm_pages "$vm" "Pages active"); inactive=$(vm_pages "$vm" "Pages inactive")
  wired=$(vm_pages "$vm" "Pages wired down"); compressed=$(vm_pages "$vm" "Pages occupied by compressor")
  free_pages=$(vm_pages "$vm" "Pages free"); speculative=$(vm_pages "$vm" "Pages speculative")
  purgeable=$(vm_pages "$vm" "Pages purgeable")
  local used_pages=$((active + wired + compressed - purgeable))
  echo "total: $(bytes_to_gb "$total_bytes")"
  echo "used: $(bytes_to_gb $((used_pages * page_size))) (active+wired+compressed-purgeable)"
  echo "wired: $(bytes_to_gb $((wired * page_size)))"
  echo "compressed: $(bytes_to_gb $((compressed * page_size)))"
  echo "cached_or_free: $(bytes_to_gb $(((inactive + free_pages + speculative + purgeable) * page_size)))"
  local pressure_level; pressure_level=$(sysctl -n kern.memorystatus_vm_pressure_level)
  case "$pressure_level" in 1) pressure_level="normal" ;; 2) pressure_level="WARN" ;; 4) pressure_level="CRITICAL" ;; esac
  echo "pressure: $pressure_level"
  echo "free_percent: $(memory_pressure 2>/dev/null | awk -F': ' '/free percentage/{print $2}')"
  sysctl -n vm.swapusage | awk '{ gsub(/M/,""); printf "swap: %.1fGB used of %.1fGB\n", $6/1024, $3/1024 }'
}

report_cpu() {
  local cores perf_cores efficiency_cores
  cores=$(sysctl -n hw.ncpu)
  perf_cores=$(sysctl -n hw.perflevel0.logicalcpu 2>/dev/null)
  efficiency_cores=$(sysctl -n hw.perflevel1.logicalcpu 2>/dev/null)
  echo "cores: $cores${perf_cores:+ (${perf_cores}P + ${efficiency_cores}E)}"
  local load; load=$(sysctl -n vm.loadavg | tr -d '{}' | xargs)
  echo "load_avg_1_5_15: $load (sustained load above $cores = saturated)"
  ensure_top_sample
  echo "usage: $(grep 'CPU usage' <<<"$TOP_SAMPLE" | sed 's/CPU usage: //')"
}

report_disk() {
  # On APFS the Data volume holds user files; / is the sealed read-only system snapshot.
  # df's Used is this volume only, but free space is shared by the whole APFS container
  # (system, VM swap, snapshots). Report container-level used = size - free so % adds up.
  df -k /System/Volumes/Data | awk 'NR==2 {
    printf "data_volume: %.0fGB free of %.0fGB (%.0f%% full)\n", $4/1048576, $2/1048576, 100-$4*100/$2
    printf "user_data: %.0fGB (remainder is system, VM swap and snapshots)\n", $3/1048576 }'
  df -k | awk 'NR>1 && $9 ~ /^\/Volumes\// { printf "external %s: %.0fGB free of %.0fGB (%s full)\n", $9, $4/1048576, $2/1048576, $5 }'
}

report_thermal() {
  local thermal; thermal=$(pmset -g therm 2>/dev/null)
  if grep -q "No thermal warning level has been recorded" <<<"$thermal" && grep -q "No performance warning level" <<<"$thermal"; then
    echo "status: nominal (no thermal or performance warnings recorded)"
  else
    echo "status: WARNING"; sed 's/^/  /' <<<"$thermal"
  fi
}

report_processes() {
  echo "top_cpu:"
  ensure_top_sample
  awk '/^PID/{f=1} f' <<<"$TOP_SAMPLE" | sed 's/^/  /'
  echo "top_memory:"
  top -l 1 -n 6 -o mem -stats pid,command,cpu,mem | awk '/^PID/{f=1} f' | sed 's/^/  /'
  # Per-process lists hide death-by-a-thousand-cuts: 400 simulator daemons or 30 Chrome
  # helpers each look small. Group by owning app to surface them.
  echo "app_groups (summed RSS; shared memory counted per process, so totals are inflated: use to rank, not as true size):"
  ps -Axo rss=,comm= | awk '
    { rss = $1; $1 = ""; path = substr($0, 2)
      if (path ~ /CoreSimulator|\/Simulator\.app\//) group = "iOS Simulator (all runtimes)"
      else if (match(path, /[^\/]+\.app\//)) group = substr(path, RSTART, RLENGTH - 5)
      else { n = split(path, parts, "/"); group = parts[n] }
      total[group] += rss; count[group]++ }
    END { for (g in total) printf "%d\t%d\t%s\n", total[g], count[g], g }' \
    | sort -rn | head -6 | awk -F'\t' '{ printf "  %6.1fGB  %4d procs  %s\n", $1/1048576, $2, $3 }'
}

report_network() {
  local interface; interface=$(route -n get default 2>/dev/null | awk '/interface:/{print $2}')
  if [[ -z "$interface" ]]; then echo "default_route: none (offline)"; return; fi
  echo "interface: $interface ($(networksetup -listallhardwareports | grep -B1 "Device: $interface" | awk -F': ' '/Hardware Port/{print $2}'))"
  echo "local_ip: $(ipconfig getifaddr "$interface" 2>/dev/null || echo none)"
  echo "router: $(route -n get default | awk '/gateway:/{print $2}')"
}

# === HELPERS ===

TOP_SAMPLE=""
# One ~1s top run shared by cpu + processes. The first top sample is since-boot
# noise, so keep only the second (real interval) sample.
ensure_top_sample() {
  [[ -n "$TOP_SAMPLE" ]] && return
  TOP_SAMPLE=$(top -l 2 -n 6 -o cpu -s 1 -stats pid,command,cpu,mem | awk '/^Processes:/{n++} n==2')
}
ioreg_value() { grep -E "^\s+\"$2\" = " <<<"$1" | head -1 | sed -E 's/.*" = //'; }
vm_pages() { grep "$2:" <<<"$1" | grep -Eo '[0-9]+' | tail -1 || echo 0; }
bytes_to_gb() { awk -v b="$1" 'BEGIN { printf "%.1fGB", b/1073741824 }'; }

main "$@"
