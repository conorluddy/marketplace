#!/usr/bin/env bash
# Size up reclaimable space on macOS: known dev caches, simulator stores, models, trash,
# plus a sweep for large folders the known list doesn't cover.
# Usage: space_hogs.sh [projects_root]   (default projects_root: ~/Development)
# Read-only: measures, never deletes. Takes ~30-60s on a well-used dev machine.
set -uo pipefail

# === PUBLIC API ===

main() {
  local projects_root="${1:-$HOME/Development}"
  results_dir=$(mktemp -d)
  trap 'rm -rf "$results_dir"' EXIT

  local known_paths; known_paths=$(known_cache_locations | cut -d'|' -f2)
  local index=0
  while IFS='|' read -r label path; do
    [[ -e "$path" ]] || continue
    measure_in_background "$results_dir/known.$((index++))" "$label" "$path"
  done < <(known_cache_locations)
  while IFS= read -r path; do
    measure_in_background "$results_dir/unlisted.$((index++))" "unlisted" "$path"
  done < <(unlisted_candidates "$known_paths")
  wait

  echo "## known reclaimable (largest first, >=100MB)"
  print_sizes "$results_dir"/known.* 102400
  echo
  echo "## unlisted large folders (>=1GB) — not in the known list; inspect before advising"
  print_sizes "$results_dir"/unlisted.* 1048576
  echo
  report_simulators
  echo
  report_node_modules "$projects_root"
  echo
  report_local_snapshots
}

# === SECTIONS ===

# label|path — each has a documented cleanup command in SKILL.md.
known_cache_locations() {
  local developer="$HOME/Library/Developer"
  cat <<EOF
Xcode DerivedData|$developer/Xcode/DerivedData
Xcode Archives|$developer/Xcode/Archives
iOS DeviceSupport|$developer/Xcode/iOS DeviceSupport
watchOS DeviceSupport|$developer/Xcode/watchOS DeviceSupport
visionOS DeviceSupport|$developer/Xcode/visionOS DeviceSupport
Xcode previews|$developer/Xcode/UserData/Previews
Simulator devices|$developer/CoreSimulator/Devices
Simulator caches|$developer/CoreSimulator/Caches
XCTest parallel clones|$developer/XCTestDevices
Playground devices|$developer/XCPGDevices
Xcode downloads|$developer/DVTDownloads
Homebrew cache|$HOME/Library/Caches/Homebrew
npm cache|$HOME/.npm
Yarn cache|$HOME/Library/Caches/Yarn
pnpm store|$HOME/Library/pnpm
bun cache|$HOME/.bun/install/cache
pip cache|$HOME/Library/Caches/pip
uv cache|$HOME/.cache/uv
Hugging Face models|$HOME/.cache/huggingface
Ollama models|$HOME/.ollama/models
LM Studio models|$HOME/.lmstudio/models
Docker Desktop disk|$HOME/Library/Containers/com.docker.docker/Data
OrbStack data|$HOME/.orbstack
Gradle cache|$HOME/.gradle/caches
Maven repo|$HOME/.m2/repository
Cargo registry|$HOME/.cargo/registry
Go module cache|$HOME/go/pkg/mod
CocoaPods cache|$HOME/Library/Caches/CocoaPods
Playwright browsers|$HOME/Library/Caches/ms-playwright
~/Library/Caches (all, overlaps above)|$HOME/Library/Caches
Trash|$HOME/.Trash
Downloads|$HOME/Downloads
EOF
}

# Children of folders where big surprises accumulate, minus known paths and their parents
# (a parent would double-count a known child). Catches things like new Xcode stores.
unlisted_candidates() {
  local known_paths="$1"
  local sweep_root child
  for sweep_root in "$HOME/Library/Developer" "$HOME/Library/Developer/Xcode" \
      "$HOME/Library/Developer/CoreSimulator" "$HOME/.cache" "$HOME/Library/Application Support"; do
    [[ -d "$sweep_root" ]] || continue
    for child in "$sweep_root"/*/; do
      child="${child%/}"
      [[ -d "$child" ]] || continue
      grep -qxF "$child" <<<"$known_paths" && continue
      grep -qF "$child/" <<<"$known_paths" && continue
      [[ "$child" == "$HOME/Library/Developer/Xcode" || "$child" == "$HOME/Library/Developer/CoreSimulator" ]] && continue
      echo "$child"
    done
  done
}

# Runtimes live outside $HOME (system-managed disk images), so du above never sees them.
report_simulators() {
  echo "## simulators"
  command -v xcrun >/dev/null || { echo "skipped: no Xcode tools"; return; }
  echo "devices: $(xcrun simctl list devices 2>/dev/null | grep -cE '\([0-9A-F-]{36}\)')"
  echo "test_clones: $(xcrun simctl --set testing list devices 2>/dev/null | grep -cE '\([0-9A-F-]{36}\)') registered, $(find "$HOME/Library/Developer/XCTestDevices" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l | xargs) folders"
  echo "runtimes:"
  xcrun simctl runtime list -j 2>/dev/null | python3 -c '
import json, subprocess, sys
runtimes = json.load(sys.stdin)
devices = json.loads(subprocess.run(["xcrun", "simctl", "list", "devices", "-j"], capture_output=True, text=True).stdout)["devices"]
for runtime in sorted(runtimes.values(), key=lambda r: (r.get("platformIdentifier", ""), r.get("version", ""))):
    platform = runtime.get("platformIdentifier", "").split(".")[-1].replace("simulator", "")
    device_count = len(devices.get(runtime.get("runtimeIdentifier"), []))
    size_gb = runtime.get("sizeBytes", 0) / 1e9
    print("  %s %s: %.1fGB, %d devices, state %s, id %s" % (platform, runtime.get("version"), size_gb, device_count, runtime.get("state"), runtime["identifier"]))
' 2>/dev/null || echo "  (unavailable)"
}

report_node_modules() {
  local projects_root="$1"
  echo "## node_modules under $projects_root"
  [[ -d "$projects_root" ]] || { echo "skipped: $projects_root not found"; return; }
  local sizes; sizes=$(find "$projects_root" -maxdepth 4 -type d -name node_modules -prune -print0 2>/dev/null \
    | xargs -0 -P 8 -n 1 du -sk 2>/dev/null | sort -rn)
  if [[ -z "$sizes" ]]; then echo "none found"; return; fi
  awk '{ total += $1; count++ } END { printf "total: %.1fGB across %d folders\n", total/1048576, count }' <<<"$sizes"
  echo "largest:"
  head -8 <<<"$sizes" | awk '{ size=$1; $1=""; printf "  %6.1fGB %s\n", size/1048576, substr($0,2) }'
}

report_local_snapshots() {
  echo "## local APFS snapshots"
  local snapshots; snapshots=$(tmutil listlocalsnapshots / 2>/dev/null | grep 'com.apple')
  if [[ -z "$snapshots" ]]; then echo "none"; return; fi
  sed 's/^/  /' <<<"$snapshots"
  # Time Machine snapshots get purged under pressure; OS-update ones persist until the update
  # installs, and both keep deleted files' blocks on disk.
  grep -q 'os.update' <<<"$snapshots" \
    && echo "note: os.update snapshots pin deleted data until the pending macOS update installs (or a restart clears them), so freed space may not show in df yet" \
    || echo "note: Time Machine snapshots are purged automatically under disk pressure"
}

# === HELPERS ===

measure_in_background() {
  local output_file="$1" label="$2" path="$3"
  ( du -sk "$path" 2>/dev/null | awk -v label="$label" -v path="$path" '{ printf "%s\t%s\t%s\n", $1, label, path }' > "$output_file" ) &
}

print_sizes() {
  local min_kb="${*: -1}"
  local files=("${@:1:$#-1}")
  cat "${files[@]}" 2>/dev/null | sort -t$'\t' -k1 -rn | awk -F'\t' -v min="$min_kb" '$1 >= min {
    printf "%8.1fGB  %-34s %s\n", $1/1048576, ($2 == "unlisted" ? "" : $2), $3 }'
}

main "$@"
