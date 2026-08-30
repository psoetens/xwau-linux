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

## hook_concourse.dll  (md5 6549e5d2, 474624 B)
- **Fix:** HD concourse ultrawide (21:9) — the 2D layer was anchored to a 16:9 slab
  and clipped on the right on backbuffers wider than 16:9 (e.g. 3440×1440).
- **Source:** `psoetens/xwa_hooks` branch `concourse-fix` = JeremyAnsel `master` + one
  hunk in `xwa_hook_concourse/hook_concourse/ImageEffect.cpp` (see
  `reports/concourse-ultrawide.patch`). Built via the fork's `build-concourse.yml`.
- Confirmed at native 3440×1440 (wine + DXVK, morallo ddraw), GOG.
- **Fix 2 (ours, `0f5e96e`):** `CreateBitmap()` ignored `CreateTexture2D`'s HRESULT, the null
  texture was cached in `g_dataBitmaps`/`g_videoBitmaps`, and `ImageEffect::DrawImage` dereferenced
  it (`GetDesc`) → page fault at `hook_concourse+0x244ae` on the mission→concourse transition
  (backtrace-3/-6). Now: failures are logged (`[CONCOURSE] CreateTexture2D failed hr=…`), never
  cached, and the surface is skipped for that frame. Branch `concourse-null-bitmap`.
- **Fix 3 (ours, `43311bc`):** large textures (>= 2M pixels) are created empty and uploaded in ~2 MB
  row bands instead of with initial data. With initial data the D3D11 runtime stages the whole image
  in one host allocation — 57 MB contiguous for the 4338x3299 HD concourse backdrop — which a
  fragmented 32-bit address space cannot supply after a few missions (measured: 415 consecutive
  creation failures in one session). After: 0 failures over 6 missions.

## ddraw_effects.dll  (md5 4c773e60, 1698304 B)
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
- **Fix 4 (ours, `de97937`):** `ResetMissionCubeMaps()` now actually releases the cube textures/SRVs
  (previously it only forced a reload, keeping ~0.5 GB resident across the transition).
- **Fix 5 (ours, `f6c986a`):** `ClearTextureBuffers()` also runs on `OnSizeChanged`, so the 134 MB
  texture scratch buffers are returned at every concourse↔flight transition instead of persisting
  through the 2D screens. Motivation: measured address-space fragmentation (largest free run 2048 MB →
  73 MB after one mission; see `reports/memory-pressure-review.md`).
- **Source:** `psoetens/xwa_ddraw_d3d11` branch `cubemap-fix` = morallo master
  (`51e03ba`) + patches `508a76d`, `c51fb36`, `de97937`, `f6c986a`. Built via the fork's
  `build-ddraw.yml`. NOTE: that workflow reports "failure" because the project has a
  post-build step copying the DLL into the upstream author's local GOG folders; the
  compile and link succeed and the artifact is good.
- Cube maps now load correctly on Linux (the "WIC failure" was address-space
  exhaustion, not a codec problem).

## hook_32bpp_net.dll  (md5 9da21da8, 2784768 B, NativeAOT win-x86)
- **Fix (ours, `1d72c63`):** the skins pipeline decoded full-size 32bpp images with PLINQ's default
  parallelism (one per core). Each in-flight decode holds tens of MB of managed buffers; on 8 cores the
  .NET GC reserved so much of the 32-bit address space during a mission load that XWA ran out of
  memory (GC OOM in `UpdateSkins`), and the GC kept ~17 segment reservations of 33–50 MB alive across
  missions, fragmenting the space (measured with VirtualQuery snapshots — see
  `reports/memory-pressure-review.md`). Now: degree of parallelism 2 in code, and an aggressive
  compacting GC after the OPT is handed to the game so the segments are released. Result: 14 mission
  cycles without failure; MEM_RESERVE at the concourse ~500 MB instead of ~900; largest free run
  ~400 MB instead of ~100–180.
- **Source:** `psoetens/xwa_hooks` branch `skins-gc-release` (= JeremyAnsel master + this change).
  Built by the fork's `build-concourse.yml` (NativeAOT publish output; the IL stub of the same name is
  34–56 KB — always check the size).

sha256 of all three is pinned in `SHA256SUMS.txt` (checked with `sha256sum -c`).
