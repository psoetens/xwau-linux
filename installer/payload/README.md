# installer/payload

Small binaries bundled in-repo and overlaid over the game dir by the installer,
on top of whatever the upstream binary step (official `XWAU2025_Linux.zip` or our
`--our-binaries` release) laid down.

## hook_concourse.dll

- **What:** the native XWAU concourse hook with our **ultrawide (21:9) fix**. Without
  it the HD concourse 2D layer is anchored to a 16:9 slab and clipped on the right
  on backbuffers wider than 16:9 (e.g. 3440×1440).
- **Source:** `psoetens/xwa_hooks` branch `concourse-fix` = JeremyAnsel upstream
  `master` + one hunk in `xwa_hook_concourse/hook_concourse/ImageEffect.cpp`
  (see `reports/concourse-ultrawide.patch`). Built via the fork's `build-concourse.yml`.
- **sha256:** `6e0cd1a968aa0d5d12b6dc3f58c81ad67a769f66f26d8bcfa8b24032821eeeb0`
- **md5:** `e2bb9499d742837f7bb1753631586be3`  (size 474112)
- Confirmed at native 3440×1440 (wine + DXVK, morallo ddraw), GOG.

The installer (`xwau_install_concourse_hook` in `installer/common.sh`) verifies the
sha256, backs up the upstream copy as `hook_concourse.dll.xwau-orig`, then copies
this in. **When JeremyAnsel merges the patch and a new `XWAU2025_Linux.zip` ships it,
this overlay becomes a no-op and can be dropped.**
