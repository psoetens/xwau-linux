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

## Address-space measurements (2026-08-28) — why these crashes cluster

Measured externally from `/proc/<pid>/maps`, summing mappings below 4 GB (the 32-bit game's usable
space) while Peter played. Raw data: `reports/ddraw-va-usage.csv`.

| moment | mapped / 4096 MB | largest free block | regions |
|---|---|---|---|
| fresh launch, concourse | 1758 (43%) | 2048 MB | 1368 |
| mission-load ramp | 2099 → 2871 → 2981 | 834 MB | ~3878 |
| **mission-load peak** | **3832 (94%)** | **112 MB** | 3336 |
| settled, in mission | ~3100 | 289 MB | 3631 |
| back at concourse after 3 cycles | 3370 (82%) | **112 MB** | 3642 |

**This is a cache, not a leak** (Peter's reading, confirmed by the numbers): the retained footprint
plateaus — +1340 MB after the first mission, ~0 after the second, +270 after the third, then stable.
XWA deliberately keeps craft/texture assets loaded for reuse across missions.

**Consequence:** steady state (~3.4 GB) + a mission-load transient (~+700 MB) does not fit the 32-bit
4 GB ceiling with HD assets, so whichever allocation comes next fails. All three signatures we chased
are that same event at different call sites:
- `LoadCubeMap` → `CreateWICTextureFromFile` needs 64 MB contiguous → `E_OUTOFMEMORY` (0x8007000E).
- `TextureSurface::Lock` → `reserve(w*h*bpp/8*2)` = 134 MB for a 4096² texture, larger than the 112 MB
  largest free block → `std::bad_alloc` (backtrace-2.txt).
- The original null-`cubeFace` page fault: the same failed load, mishandled.

**Therefore** there is no leak to fix upstream. The available levers are: reduce the peak (done — the
release-before-decode patch frees the old cube map first), degrade instead of crash (done — the
null-safety patch), or reduce the steady state (config: a lower XWAU preset / fewer HD assets).
Practical user workaround for repeated sorties: restart the game between missions to regain the full
2 GB of contiguous headroom.
