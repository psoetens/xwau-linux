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

## ddraw_effects.dll  (md5 56466d4c, 1697280 B)
- **Fix 1:** NULL `ID3D11Texture2D::GetDesc` crash on the concourse↔3D mission
  transition (return-from-mission). The official zip ships `6c63eddc`, which crashes.
  Already fixed in morallo master (`51e03ba`) but absent from the released zip.
- **Fix 2 (ours):** crash in `XwaD3dRendererHook.cpp::LoadCubeMap` when a cube face
  fails to load — two inner `HRESULT res` declarations shadowed the function-scope
  `res`, so `SUCCEEDED(res)` always saw the initial `S_OK` and the code dereferenced a
  null `cubeFace`. (MSVC even eliminated the error branch as dead code.) Reachable on
  Linux/wine, where `CreateWICTextureFromFile` can fail for faces that load on Windows:
  XWA died with a null-page fault when mission cube maps loaded — e.g. returning from a
  mission to the briefing room. Now the cube map is skipped and the failing file +
  HRESULT are logged (`[DBG] [CUBE] COULD NOT LOAD CUBEFACE ...`, visible with
  `WINEDEBUG=+debugstr`).
- **Fix 3 (ours):** `LoadCubeMap` released the previous cube map only *after* decoding
  the first new face, so a reload needed the old cube map (6 faces + mips, ~0.5 GB for
  4096x4096 faces) and the new 64 MB face at once. In a 32-bit process that exhausted
  the address space and every reload dropped its cube maps (E_OUTOFMEMORY). Releasing
  before the face loop fixed it: verified 6/6 cube maps load with 0 failures and 0 wine
  OOM allocations, where before 2 failed with three failed 49/64 MB allocations.
- **Source:** `psoetens/xwa_ddraw_d3d11` branch `cubemap-fix` = morallo master
  (`51e03ba`) + the LoadCubeMap patches (`508a76d`, `c51fb36`). Built via the fork's
  `build-ddraw.yml`. NOTE: that workflow reports "failure" because the project has a
  post-build step copying the DLL into the upstream author's local GOG folders; the
  compile and link succeed and the artifact is good.
- Cube maps now load correctly on Linux (the "WIC failure" was address-space
  exhaustion, not a codec problem).

sha256 of both is pinned in `SHA256SUMS.txt` (checked with `sha256sum -c`).
