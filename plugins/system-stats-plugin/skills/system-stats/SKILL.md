---
name: system-stats
compatibility: macOS only (uses pmset, ioreg, vm_stat, top, xcrun simctl). No sudo.
description: Check this Mac's health — battery (charge, health, cycles), memory pressure and swap, CPU load, disk space, thermal throttling, top processes, network — and explain what's wrong and how to fix it. Use this whenever the user asks how their machine is doing, why it's slow/hot/laggy, whether the fan or beachball is something to worry about, how much battery/RAM/disk is left, what's eating CPU or memory, why builds are sluggish, or wants to free up disk space — even if they don't say "stats" (e.g. "my laptop is crawling", "am I out of space?", "is my battery dying?", "what's hogging RAM?").
---

# System Stats

Snapshot macOS health, flag what's actually wrong, and suggest a concrete fix. The value isn't raw numbers. Anyone can run `top`. What matters is saying "swap is nearly full because one background daemon is holding 6GB, so restart it".

## Collect

Run the bundled collector. It's read-only, needs no sudo and takes about 2s:

```bash
scripts/collect.sh                 # everything
scripts/collect.sh battery         # one or more sections:
                                   # system battery memory cpu disk thermal processes network
```

For a single number (scripting, thresholds, "is RAM over 80%?"), use `scripts/metric.sh battery|battery-health|ram|swap|cpu|disk`. It prints one float, 0–1, where 1.00 = full. The `/battery`, `/ram` and similar skills wrap it.

Scope to the question: "how's my battery" → `battery`; "why is it slow" → `memory cpu thermal processes`; "how am I doing" → everything. A narrow question gets a narrow answer, so don't pad a battery question with network stats.

**Disk space hunting:** when the user asks about space or freeing it, run `scripts/space_hogs.sh [projects_root]` (default `~/Development`). It takes about 30–60s, so tell the user it's scanning. It only measures and never deletes. It reports:
- **known reclaimable**: dev caches, simulator stores, model stores, Trash and Downloads. Each has a cleanup command below.
- **unlisted large folders**: anything ≥1GB under `~/Library/Developer`, `~/.cache` or `~/Library/Application Support` that isn't on the known list. These are often the biggest surprise, so look at what they are (app name, contents) before calling them safe.
- **simulators**: device counts, test clones, and runtimes with their device counts. Runtimes live outside `$HOME`, so du never sees them.
- node_modules totals and Time Machine snapshots.

For a "why is it slow" question, don't run the scan by default. It's slow and the answer is usually memory or processes. Run it only if the disk is under ~15GB free; otherwise flag the disk row and offer the scan.

## Interpret

Judge each metric against these thresholds. Status: ✅ fine · ⚠️ watch · 🔴 act now.

| Metric | ✅ | ⚠️ | 🔴 | Notes |
|---|---|---|---|---|
| Battery charge | — | <20% on battery | <10% on battery | Low charge while *charging* is not a problem; just note it. |
| Battery health (`health`, Apple's figure) | ≥85% | 80–84% | <80% | Apple calls <80% "Service Recommended". `health_raw` is the uncorrected gauge; quote Apple's number, mention raw only if asked. |
| Cycle count | <800 | 800–1000 | >1000 | M-series laptops are rated for 1000 cycles. |
| Memory `pressure` | normal | WARN | CRITICAL | **This is the real RAM signal.** High "used" is normal on macOS because the OS fills RAM with cache on purpose. |
| Swap used | <25% of total | 25–75% | >75% *and* pressure ≥ WARN | Swap alone is history. It persists after a spike until reboot. Combine it with pressure: high swap with normal pressure means "a past spike; reboot to reclaim it". |
| Load average (vs cores) | < cores | 1–2× cores | >2× cores sustained (5/15-min) | Cross-check with `usage` idle%. **High load with mostly idle CPU = threads blocked on disk I/O or stuck processes, not CPU work.** Look for spindump, mds/mdworker (Spotlight), backupd, or a hung build. |
| CPU idle | >50% | 20–50% | <20% | A single process pinned near 100% is often a runaway; name it. |
| Disk used (`data_volume`) | <80% | 80–90% | >90% or <20GB free | macOS needs headroom for swap, updates and APFS snapshots. Under ~10GB free, things break. Finder can show more "available" than `df` because it counts purgeable space. |
| Thermal | nominal | — | any warning | Apple Silicon rarely throttles. A recorded warning means sustained heavy load or blocked vents. |

**Read `app_groups` before `top_memory`.** It sums every process per app, which is how death by a thousand cuts shows up. The totals are inflated by shared memory, and the Simulator total can exceed physical RAM. Use them to rank, not as true sizes. One booted iOS Simulator is about 500 processes and many GB, and Chrome is 25+ helpers. If "iOS Simulator" leads the groups, `xcrun simctl shutdown all` is usually the single biggest win. Note that RSS undercounts swapped or compressed memory, so a daemon can look small in groups but large in `top_memory`.

Per-process memory in `top_memory` is physical footprint. Anything over ~2GB that isn't an obvious heavy app (browser, Xcode, VM, Simulator, LLM) is worth naming. If `mds`/`mds_stores`/`fseventsd` are busy during builds, suggest adding `~/Library/Developer/Xcode/DerivedData` to System Settings > Spotlight > Search Privacy. Background daemons like `watchman`, `mds_stores` or language servers ballooning to multi-GB are classic culprits, and restarting them is usually safe.

## Report

Use this shape. It's scannable in a terminal:

```
**<One-line verdict, e.g. "Mostly healthy, but disk is critically full and swap is maxed.">**

| | Status | Detail |
|---|---|---|
| 🔋 Battery | ✅ | 91% health, 312 cycles · 18%, charging (70W) |
| 🧠 Memory | ⚠️ | Pressure normal, but swap 7.2/8GB · node 5.1GB |
| ⚙️ CPU | ✅ | 80% idle · load 18 on 10 cores (I/O-bound, not CPU) |
| 💾 Disk | 🔴 | 96% full, 19GB free of 494GB |
| 🌡️ Thermal | ✅ | Nominal |

**Fix first**
1. <Highest-impact action, with the exact command or click path>
2. ...
```

- Lead with the verdict. Order the table rows by severity, worst first, unless everything is fine.
- Only include rows for the sections you collected.
- "Fix first" lists only real problems (⚠️ and 🔴), at most 3–4, ordered by impact. If everything is ✅, say so and skip the list.
- Translate numbers into consequences. "19GB free" means less than "19GB free: one Xcode build plus a macOS update could fill it".
- For disk-space answers, add a reclaim table from `space_hogs.sh` (top items with GB and the cleanup command), with the total reclaimable at the bottom.

## Cleanup commands

Suggest these, but **don't run anything destructive without the user's explicit go-ahead**. Deleting caches is usually safe, but it's their machine and some "caches" (Docker volumes, Ollama models, Downloads) hold things they want.

| Item | Command | Safe? |
|---|---|---|
| Xcode DerivedData | `rm -rf ~/Library/Developer/Xcode/DerivedData/*` | Yes, rebuilds on next build |
| XCTest parallel clones | `xcrun simctl --set testing delete all`, then remove leftover UUID folders in `~/Library/Developer/XCTestDevices` | Yes. Xcode re-clones on the next parallel test run |
| Playground devices | `xcrun simctl --set ~/Library/Developer/XCPGDevices delete all` | Yes |
| Simulator devices | `xcrun simctl delete unavailable` first. Then ask which to keep and `xcrun simctl delete <udid>` the rest. `xcrun simctl erase all` wipes data but keeps devices | Ask first: custom-named devices (screenshot rigs, locales) are often deliberate |
| Simulator runtimes | Runtimes showing `0 devices` in the scan → `xcrun simctl runtime delete <id>` | Yes once unused; re-downloadable in Xcode > Settings > Components. Keep the newest even if unused |
| iOS DeviceSupport | Delete old iOS version folders and keep the latest 1–2 | Yes, re-created when a device connects |
| Xcode previews | `xcrun simctl --set previews delete all` | Yes |
| npm / pnpm / yarn / bun | `npm cache clean --force` · `pnpm store prune` · `yarn cache clean` · `bun pm cache rm` | Yes, re-downloads on demand |
| uv / pip | `uv cache clean` · `pip cache purge` | Yes |
| Homebrew | `brew cleanup --prune=all` | Yes |
| node_modules | `npx npkill` (interactive), or `rm -rf` stale projects' folders | Yes for inactive projects |
| Docker | `docker system prune -a` (add `--volumes` only if sure) | Removes unused images; volumes may hold data |
| Ollama / HF / LM Studio | `ollama list` → `ollama rm <model>` | Only models they no longer use |
| Trash | Empty Trash | Yes |
| Swap / ballooned daemon | Quit the offending app, `watchman shutdown-server`, or reboot | Yes |

## Gotchas

- **du overstates simulator savings.** Test clones and simulator devices are APFS copy-on-write clones that share blocks, so du counts shared data again for each clone. Deleting a few hundred GB "by du" of simulator clones can free a small fraction of that. Present simulator sizes as "up to", and check `df` after any cleanup to report what was actually freed.
- **Snapshots pin deleted data.** If `tmutil listlocalsnapshots /` shows `com.apple.os.update-*` (especially `MSUPrepareUpdate`, a downloaded pending macOS update), deleted files stay on disk until the update installs or the snapshot expires. Tell the user that installing the pending update, or restarting, may release more. These snapshots can't be removed with `tmutil` without sudo.

- `top`'s first sample is since-boot noise. The collector handles this; if you run `top` yourself, use `-l 2` and read the second sample.
- `pmset -g therm` saying "No thermal warning level has been recorded" is the normal healthy state.
- Desktop Macs report `present: no` for battery, so skip that row.
- SSID is redacted by macOS privacy unless the terminal has Location permission. Don't try to work around it.
