# ddraw LoadCubeMap crash (mission → briefing room) — fixed; root cause of the load failure identified

**Date:** 2026-08-28 · **Plan:** `.claude/plans/ddraw-cubemap-crash.md`
**Install:** GOG standalone, fresh v0.6, 3440×1440, Kron4ek wine-11.11 new-WoW64 + DXVK.

## Outcome
Crash **fixed** and the cube maps now load correctly (user-confirmed: "no crash, back in briefing room"). The failing cube map is now
skipped instead of taking the process down, and the reason is logged.

## The crash
`backtrace.txt` resolved against the linker `.map` of the exact running build (`40a68a77`):
```
xwingalliance+0xcd14c → D3dOptCreateD3DfromTexture → D3dOptCreateTexture
  → D3dOptCreateTextureColorLight → LoadMissionCubeMaps → LoadCubeMap +0x2bc
  page fault on read of 0x00000000 (movl (%eax),%ecx)
```
**Cause:** in `XwaD3dRendererHook.cpp::LoadCubeMap`, two inner `HRESULT res` declarations shadowed the
function-scope `res`, so `SUCCEEDED(res)` always saw the initial `S_OK`; `cubeFace` stayed null and was
dereferenced. MSVC even **eliminated the error branch as dead code** — the string
`"COULD NOT LOAD CUBEFACE"` is absent from the old DLL and present in the fixed one, which proves the
handler was provably unreachable.

**Fix** (`psoetens/xwa_ddraw_d3d11` branch `cubemap-fix`, commit `508a76d`): assign the outer `res`
instead of shadowing it; also guard `cubeFace != nullptr`, release the previous iteration's face at the
top of the loop (a stale face could otherwise be copied for a failed one), and log the failing file name
plus HRESULT. Windows behaviour is unchanged (loads succeed there).

Shipped as `installer/payload/ddraw_effects.dll` md5 `62e50358` (1697280 B), sha256
`0559bb5fcb654e6a9f8715681ba98d7175013e6445d4b614d6fba0edd62d917e`, replacing `40a68a77`.

## Why the load fails on Linux — it is NOT a codec problem
Captured with `WINEDEBUG=+debugstr`:
```
[CUBE] COULD NOT LOAD CUBEFACE [0] (Effects\CubeMaps\AzzameenSunrise\AzzameenNoBloom.Right.0.jpg).
       Error: 0x8007000e, cubeFace: null
[CUBE] COULD NOT LOAD CUBEFACE [0] (Effects\CubeMaps\blankStarfieldBlue\...Right.0.jpg).
       Error: 0x8007000e, cubeFace: null
wine: err:virtual:allocate_virtual_memory out of memory, size 0x04010000 (64 MB), 0x0315d000 (49 MB)
```
`0x8007000E` = **E_OUTOFMEMORY** — 32-bit address-space exhaustion, not a missing/broken WIC codec.

Evidence it is purely size/pressure driven:
| cube map | face size | decoded | result |
|---|---|---|---|
| `AzzameenSunrise` | **4096×4096** | **64 MB** | fails (matches the 64 MB failed alloc exactly) |
| `blankStarfieldBlue` | large | ~49 MB | fails (matches the 49 MB failed alloc) |
| `blankStarfieldBlue_illum` | 64×64 | 16 KB | always succeeds |

**First** load pass (entering) — all three succeeded. **Second** pass (returning from the mission) — both
large ones failed: the mission's own resources have consumed the address space by then.

## Root fix: release the previous cube map before decoding new faces (commit `c51fb36`)
`LoadCubeMap` released the previous `*cubeTexture` / `*cubeTextureSRV` **after** decoding the first new
face, so a reload had to hold the old cube map (6 faces + mips — ~0.5 GB for 4096² faces) *and* the new
64 MB face simultaneously. Moving the release before the face loop (and nulling the pointers) frees that
first. Safe because the caller gates rendering on the return value (`bRenderAllRegions` /
`bRenderInThisRegion[]`, see `Direct3DDevice.cpp:5157`, `PrimarySurface.cpp:3786/6403/6791`), so null
pointers are never bound.

**Verified on the same replay (mission → briefing room):**

| | before | after |
|---|---|---|
| cube map load attempts | 6 | 6 |
| failures | **2** | **0** |
| wine failed allocations | 3 (49 MB, 64 MB ×2) | **0** |

Shipped as `installer/payload/ddraw_effects.dll` md5 `56466d4c`, sha256
`6664949f0b01458aecb1293926cb98ad12e9ec3ed14956f67affe6daf05163c0`.

## Why cube maps load in the briefing room at all
Peter asked why a 2D view loads mission skyboxes. `LoadMissionCubeMaps()` has a single call site — inside
`D3dOptCreateTextureColorLight()`, with upstream's own comment:
> *"We can piggy-back on this hook to load the cubemaps while the mission is loading. This isn't a very
> elegant solution, but it should get the job done"*

So the load is triggered by **OPT (3D model) texture creation**, not by entering flight. The briefing room
renders a 3D craft model, so it pays the full cube-map cost (~0.5 GB of address space) for skyboxes it
cannot display. Guarded only by `*missionIndexLoaded != prevMissionIndex`. Loading only when actually
entering flight would be a worthwhile upstream improvement.

## Status
- Crash fixed **and** cube maps restored on Linux; both user-confirmed.
- Not yet sent upstream to morallo — both patches are upstream-shaped and ready (`508a76d`, `c51fb36`).
- Open, unrelated: a black rectangle appears behind the briefing-room 3D craft model and scales with it
  when the model zooms in/out. Reported by Peter; not investigated yet.
- CI note: `build-ddraw.yml` reports "failure" because the vcxproj has a post-build step copying the DLL
  into the upstream author's local `C:\Program Files (x86)\GOG Galaxy\Games\...` folders; compile and
  link succeed and the artifact is valid.
