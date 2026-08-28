# Session hand-off — 2026-08-28 (v0.6-native-consolidation)

## State of the repo
- Branch `v0.6-native-consolidation`, **nothing pushed** to origin. Last commits: installer overlay
  mechanism (`e844c59`), payload updates through `ff7fc9a`, tooling `42e18d6`.
- **Uncommitted, intentional:** `installer/common.sh` hunk for `xwau_steam_roots()` (require
  `steamapps/libraryfolders.vdf`; the native `~/.local/share/Steam` is a decoy stub holding only our GE-Proton
  donor). Proven during the Steam reinstall; commit it when the Steam path is re-tested.
- Also modified, uncommitted: `reports/concourse-ultrawide-bug.md` (long Discord draft with the superseded
  GetSurfaceDC theory; `concourse-ultrawide-bug-concise.md` is the authoritative hand-off — either update or drop the long one).
- Untracked WIP zips / plans / scratch reports in the tree (71 files) — not part of any commit.

## What ships in `installer/payload/` (overlaid on both install paths by `xwau_install_payload_overlays`)
| file | md5 | source |
|---|---|---|
| hook_concourse.dll | 6549e5d2 | psoetens/xwa_hooks `concourse-null-bitmap` @ 43311bc (ultrawide ImageEffect fix, null-safe CreateBitmap, banded upload) |
| hook_32bpp_net.dll | 9da21da8 | psoetens/xwa_hooks `skins-gc-release` @ 8458c1c (parallelism 2, GC release after OPT hand-off) |
| ddraw_effects.dll | 4c773e60 | psoetens/xwa_ddraw_d3d11 `cubemap-fix` @ 7c2e1cd (LoadCubeMap null-safety, release-before-decode, release on reset, scratch release on OnSizeChanged; also carries VaSnapshot.cpp, off by default) |

Fork branch `concourse-fix` @ a93853d holds only the ultrawide patch (`reports/concourse-ultrawide.patch`).
CI: `build-concourse.yml` (native + both NativeAOT hooks; check DLL sizes — IL stubs are 34–56 KB) and
`build-ddraw.yml` (always reports "failure" from an upstream post-build copy step; the artifact is valid).

## GOG test install (`~/src/GOG/app`)
Fresh v0.6 install + the three overlays above (verified against SHA256SUMS). Extra launchers left there:
`xwa-linux-launch-cubedebug.sh` (WINEDEBUG=+debugstr → `~/xwa-cube-debug.log`). Snapshot marker
`va_snapshots/enable` removed; archived runs in `~/src/GOG/app/va_snapshots-run{5,6,7-segsize,8-banded,9-gcrelease}`
and `~/xwa-*-run*.{csv,log}` — safe to delete.

## Findings (details in reports/)
- `memory-pressure-review.md` — the 32-bit address-space story, per-run tables, per-change MB contributions.
- `ddraw-cubemap-crash.md`, `concourse-ultrawide-bug-concise.md` + patch — upstream hand-off material.
- The "PLAY MISSION" box offset is intended layout (not a bug). The 4338x3299 texture is the HD map-icon
  atlas (36 % empty — upstream content suggestion, not ours to change).

## Open agenda
1. **Steam**: configured GE-Proton10-34 + `PROTON_USE_WOW64=1` for appid 361670 (Flatpak Steam; wrapper dir
   granted via flatpak override). Never tested since; then bake that into `install-xwau-steam.sh`.
2. **Push** the branch; decide whether `DOTNET_PROCESSOR_COUNT=2` goes into the shipped launchers
   (redundant now that the hook bounds parallelism in code — probably not needed).
3. **Upstream PRs**: JeremyAnsel/xwa_hooks ← `concourse-fix`, `concourse-null-bitmap`, `skins-gc-release`;
   morallo/xwa_ddraw_d3d11 ← `cubemap-fix` (drop VaSnapshot or keep as opt-in debug). Ask morallo to
   republish XWAU2025_Linux.zip from master (it ships the old crashing ddraw).
4. Optional: the briefing-room black rectangle during the craft zoom (cosmetic, cause unknown).
