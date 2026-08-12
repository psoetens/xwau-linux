# Bug: HD concourse 2D layer left-anchored at ~16:9 on ultrawide (21:9)

**For:** JeremyAnsel — `xwa_hooks` → `xwa_hook_concourse` (the `hook_concourse_net` .NET renderer).
**From:** the XWAU-on-Linux effort (Peter Soetens + Claude), 2026-08.
**Repro is trivially toggleable (see below), so a rebuilt DLL is easy to verify.**

## Symptom
On a 21:9 display (3440×1440), in the concourse / mission-briefing screens:
- The **3D** content (rotating ship) fills the **full** backbuffer width.
- The **2D** concourse — background art, the 2D UI, AND the mouse cursor — is drawn
  only across the **left ~16:9** of the backbuffer (≈2560 px); the right side is
  black and the cursor cannot enter it.
- Forcing a **16:9 backbuffer** (e.g. `wine explorer /desktop=XWA,2560x1440`) makes
  it **disappear** — 2D fills fully. So the 2D layer is sized to the *artwork's*
  16:9 aspect and **left-anchored**, independent of the (wider) backbuffer.
- No `xwa_ddraw` config affects it (`PreserveAspectRatio`, `hook_resolution`).

## It is NOT in the ddraw shim
Traced `morallo/xwa_ddraw_d3d11` (commit `51e03ba`). In the non-VR HD-concourse
path, `PrimarySurface::GetDC` hands the concourse renderer the **full** backbuffer:
`pDC->width = _backbufferWidth (3440)`, `pDC->height = _backbufferHeight (1440)`,
`displayWidth/Height = 640/480`. ddraw does the final composite as a 1:1
`ResolveSubresource(_backBuffer, _offscreenBuffer)` — no crop, no viewport. So
ddraw provides the full width; the cap is applied downstream by the concourse hook.

## Root cause — `hook_concourse_net`, `Main.cs`, `DrawItem`
`xwa_hook_concourse/hook_concourse_net/hook_concourse_net/Main.cs`:
- `GetBackgroundWidth()` (≈L796–813): `backgroundWidth = MultiplyDiv(HD.Width, dc.Height, HD.Height)` = the art scaled to `dc.Height` **preserving the art's aspect** → for 16:9 art on 1440 that's **2560**, regardless of `dc.Width` (3440).
- `DrawItem` computes `backgroundOffsetX = (dc.Width - backgroundWidth) / 2` (≈L829) — a **centering** offset — but only the **`isBackgroundWide`** branches use it
  (L899/904/1009/1058: `destinationX = isBackgroundWide ? backgroundOffsetX + … : MultiplyDiv(positionX, dc.Height, dc.DisplayHeight)`). When `IsBackgroundWide()` is **false** (the XWAU 16:9 backgrounds aren't flagged "wide"), the `else` maps from a `positionX`-based **origin at the left**, with no centering.
- The background draw itself has two branches (≈L913–925): the `isNewImage && !isSameAspectRatio` branch **centers** (`destinationX = (dc.Width - backgroundWidth)/2`), but the `else` branch left-anchors (`destinationX = MultiplyDiv(positionX, dc.Height, dc.DisplayHeight)`, `positionX==0` → 0).
- There *is* a centering helper elsewhere (≈L1074:
  `destinationX += dc.Width/2 - MultiplyDiv(dc.DisplayWidth, dc.Height, dc.DisplayHeight)/2;`) that centers the height-scaled 1920-wide content — but it is not applied to the background/briefing/cursor path the ultrawide case hits.
- The **cursor** is XWA's own `XwaDrawCursor` (0x0055B630, wrapped by `DrawCursor()` in `XwaConcourseHook.cpp`), mapped through the same left-anchored rect, so it's clamped identically.

Net: on a backbuffer **wider than the art's aspect** and with `isBackgroundWide==false`,
the 2D concourse (+ its cursor) lands in the left `backgroundWidth`-px slab, right = black.

## Proposed fix (please verify against the wide/HD/VR paths — you know the intent)
Center the 2D concourse horizontally when the backbuffer is wider than the scaled
content — i.e. apply the already-computed centering offset to the **non-`isBackgroundWide`**
and background-draw branches (and thus the cursor). Concretely, one of:
- In `DrawItem`, when not `isBackgroundWide`, add the L1074-style offset
  `+ (dc.Width - MultiplyDiv(dc.DisplayWidth, dc.Height, dc.DisplayHeight))/2` to every
  `destinationX = MultiplyDiv(positionX, dc.Height, dc.DisplayHeight)` (items,
  background else-branch, and the cursor mapping); **or**
- Treat `dc.Width > backgroundWidth` as "wide" so the existing `backgroundOffsetX`
  centering path is taken uniformly.

Either yields a centered concourse (symmetric bars) on ultrawide, matching the 3D.
(We're happy with centered/letterboxed; a full-stretch option gated on a config is
also fine if you prefer.)

## Easy verification
Rebuild `hook_concourse_net.dll`; on a 21:9 desktop the concourse/briefing 2D + cursor
should now be centered and reach symmetric edges (no right-only black). We can test
a rebuilt DLL immediately on GOG + Steam under wine/Proton.
