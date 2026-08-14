# installer/payload

Small binaries bundled in-repo and overlaid over the game dir by the installer,
on top of whatever the upstream binary step (official `XWAU2025_Linux.zip` or our
`--our-binaries` release) laid down. Both sources ship stock upstream binaries with
Linux/ultrawide bugs we've since fixed.

The installer helper `xwau_install_payload_overlays` (in `installer/common.sh`)
verifies every file here against `SHA256SUMS.txt`, backs up each upstream copy as
`*.xwau-orig` (once), then copies ours in — on BOTH install paths. To add a fix:
drop the file here and add its line to `SHA256SUMS.txt`. **When upstream ships a fix
and a new `XWAU2025_Linux.zip` carries it, delete that file + its SHA256SUMS line;
the overlay for it becomes a no-op.**

## hook_concourse.dll  (md5 e2bb9499, 474112 B)
- **Fix:** HD concourse ultrawide (21:9) — the 2D layer was anchored to a 16:9 slab
  and clipped on the right on backbuffers wider than 16:9 (e.g. 3440×1440).
- **Source:** `psoetens/xwa_hooks` branch `concourse-fix` = JeremyAnsel `master` + one
  hunk in `xwa_hook_concourse/hook_concourse/ImageEffect.cpp` (see
  `reports/concourse-ultrawide.patch`). Built via the fork's `build-concourse.yml`.
- Confirmed at native 3440×1440 (wine + DXVK, morallo ddraw), GOG.

## ddraw_effects.dll  (md5 40a68a77, 1696768 B)
- **Fix:** NULL `ID3D11Texture2D::GetDesc` crash on the concourse↔3D mission
  transition (return-from-mission). The official zip ships `6c63eddc`, which crashes.
- **Source:** a clean build of `morallo/xwa_ddraw_d3d11` **master** (`51e03ba`), which
  already contains the fix — no local patch. Built via the fork's `build-ddraw.yml`.
- Confirmed on GOG: enter + exit a mission with no crash, 2D correct.

sha256 of both is pinned in `SHA256SUMS.txt` (checked with `sha256sum -c`).
