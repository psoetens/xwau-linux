# HD concourse 2D cut off on ultrawide (21:9) — fix confirmed

**For:** JeremyAnsel — `xwa_hooks` → `xwa_hook_concourse` (native `hook_concourse.dll`).
**Patch:** `concourse-ultrawide.patch` (one hunk in `ImageEffect.cpp`, applies cleanly on `master`).
**Tested:** XWAU on Linux (wine + DXVK, morallo `ddraw` D3D11), GOG, real 3440×1440 desktop.

## Symptom
On a backbuffer wider than 16:9 (e.g. 3440×1440) the HD concourse 2D layer is drawn but
**anchored to a left-origin 16:9 slab and clipped on the right** — content past ~16:9 width is cut
off (thin left bar, large right bar over the art). At a 2560×1440 (16:9) backbuffer it is pixel-perfect;
only the backbuffer **width** matters. Same binaries/config either way.

## Root cause — `ImageEffect::DrawImage`
`GetSurfaceDC` deliberately clamps `dc->width` to the 16:9 width (`min(width, height*16/9)`), and the
draw path centers content in the full backbuffer via `offsetX = (g_screenWidth - dc->width)/2`
(both `DrawSurfaceDelegate` and `DrawSurfaceTexture` do this, so the destination point is already
correctly offset). **But `ImageEffect::DrawImage` derives its NDC size, D3D viewport and scissor from
the clamped `dc->width`:**
```cpp
D2D1_SIZE_U targetPx = { dc->width, dc->height };   // clamped 16:9 width (e.g. 2560)
...
constantBuffer.xformRow1[2] = (FLOAT)targetPx.width; // NDC divisor
...
LONG sx1 = (LONG)targetPx.width;                     // scissor right
...
D3D11_VIEWPORT vp = { 0,0,(FLOAT)targetPx.width,(FLOAT)targetPx.height,0,1 };
```
So even though each item's destination X already includes the centering offset, the viewport+scissor
only span a 2560-wide slab of a 3440-wide render target, and the NDC divisor is 2560 — everything is
squeezed/anchored into the left 16:9 region and clipped on the right.

## Fix (patch attached)
Use the **actual render-target width** for `targetPx` instead of the clamped `dc->width` (query the
RTV's texture). Guarded with `>`, so it is a **no-op** when they already match (16:9-or-narrower
backbuffers, and Windows where `GetDC` reports the true width):
```cpp
D2D1_SIZE_U targetPx = { dc->width, dc->height };
if (dc->d3d11RenderTargetView != nullptr) {
    ID3D11Resource* rtRes = nullptr; dc->d3d11RenderTargetView->GetResource(&rtRes);
    if (rtRes) { ID3D11Texture2D* rtTex = nullptr;
        if (SUCCEEDED(rtRes->QueryInterface(__uuidof(ID3D11Texture2D), (void**)&rtTex)) && rtTex) {
            D3D11_TEXTURE2D_DESC d = {}; rtTex->GetDesc(&d);
            if (d.Width  > targetPx.width)  targetPx.width  = d.Width;
            if (d.Height > targetPx.height) targetPx.height = d.Height;
            rtTex->Release(); }
        rtRes->Release(); } }
```
Now the viewport/scissor/NDC span the full backbuffer, the already-centered content lands centered
with symmetric bars, and nothing is clipped.

## Verification
Rebuild `hook_concourse.dll`; on 21:9 the concourse 2D (background, animations, cursor, door
highlights) is centered with symmetric black bars and no right-side clipping. Toggle the repro with a
2560- vs 3440-wide backbuffer. Confirmed on our GOG + Steam Linux installs.

## Notes / non-issues
- We initially suspected `GetSurfaceDC`/`g_screenWidth`; that was wrong — the offset is fine, only
  `ImageEffect`'s target size was stale. No `Main.cs` / `.NET` change is needed.
- The "PLAY MISSION" / simulator hover boxes drawing offset from the door is **intended dev layout**
  (the box is drawn centered on the holo-projector; the click registers correctly). Not addressed.
