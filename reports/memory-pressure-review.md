# 32-bit address-space pressure in XWAU-on-Linux — critical review with measurements (2026-08-28)

Tooling: `tools/memdiag/` (README there). Setup: GOG standalone, Kron4ek wine-11.11 new-WoW64, DXVK 2.7.1 (GE-Proton10-34), 8 cores,
3440×1440. Sampled every 5 s from `/proc/<pid>/maps`+`smaps` below 4 GB: class breakdown
(`memory-classes-run1.csv`), largest anon regions, and contiguous free runs counting **unmapped gaps
and anonymous PROT_NONE placeholders as free** (`memory-freeruns-run3.log`).

## Corrections to earlier conclusions (mine)
| earlier claim | measurement | verdict |
|---|---|---|
| "Reserved (PROT_NONE) VA is consumed" | a hook-free 32-bit `cmd.exe` in the same wine shows **one 1650 MB PROT_NONE block** at `0x00dd0000–0x68000000`: wine's placeholder for the 32-bit space, carved out on demand | **wrong** — PROT_NONE ≈ free-but-reserved |
| H2 "two ~400 MB blocks are .NET GC reservations" | they are the leftover of that placeholder (R2 ends exactly at 0x68000000); `DOTNET_GCHeapHardLimit` reached the process and changed nothing | **falsified** |
| H1 "DXVK maps GPU memory into the 32-bit space" | `/dev/nvidia*` mappings: 32 MB idle, 72 MB in mission | **falsified** |
| "wine `out of memory for allocation` lines = real failures" | they also fire when an allocator *probes* a size and retries smaller (the .NET GC does); run 3 logged three while a 1.1 GB run was free | **unreliable signal** |
| "the game leaks / caches 1.6 GB" (both readings) | see below: usage grows, but the killer is fragmentation | partly wrong |

## What the space actually looks like
| moment | mapped | truly used (rw/x + files) | free (gaps+placeholders) | runs | largest run |
|---|---|---|---|---|---|
| fresh concourse | 1758 | ~690 | 3415 | 224 | 2048 MB |
| mission load peak (run 1) | 3832 | ~2400 | — | — | — |
| during load (run 3) | — | — | 2236 | 308 | 1761 MB |
| at the exit-mission crash (run 3) | — | — | **1876** | **376** | **73 MB** |

Composition of the used part at baseline: game process heap **382 MB `rwx`** (the exe has no
NX-compat flag, so wine gives it an executable heap) + 49 MB second heap segment, ~60 MB wine PE DLLs,
small DXVK mappings. During a mission `anon rw` grows by ~1.1 GB: OPT/skin textures (each DirectDraw
texture surface keeps a CPU copy of `w*h*bpp/8*2` — image + mip chain — for its whole life,
`TextureSurface.cpp:56/679`), ddraw scratch buffers, and the two NativeAOT heaps.

**Fragmentation, not exhaustion.** Sub-1 MB anonymous regions go 961 → 2831 across one mission; free
runs 224 → 390 while the largest free run collapses 2048 → 73 MB. Thousands of 1–16 MB texture blocks
are allocated during load and freed at exit, leaving holes too small for the next big contiguous request
(64 MB cube face, 134 MB `TextureSurface::Lock` scratch = `w*h*4*2` for a 4096² texture, 134 MB
`g_colorMapBuffer = size*8`). That is why the failures cluster on the **second** entry.

## The .NET skins pipeline (`hook_32bpp_net`)
`UpdateSkins` runs `distinctSkins.AsParallel().ForAll` and `opt.Textures...AsParallel().ForAll` with
default parallelism (= 8 cores), each task decoding full-size 32bpp images. Capping the GC at 416 MB
(`DOTNET_GCHeapHardLimit=0x1A000000`) **crashed on the first mission** with
`System.AggregateException (Out of memory) at hook_32bpp_net.Main.UpdateSkins` — the Steam failure
signature — so the transient .NET peak is **> 416 MB** with 1.7 GB of VA still free. No static caches
in the hook: post-mission .NET memory is garbage, retained only by GC policy. Candidate levers, untested:
`DOTNET_GCConserveMemory` (compaction/decommit, no cap) and reducing parallelism
(`DOTNET_PROCESSOR_COUNT` — the knob string exists in the DLL; effect on NativeAOT unverified).

## The exit-mission crash is a separate bug (fixed plan: concourse-null-bitmap-crash.md)
backtrace-3 and -6: `hook_concourse` +0x244ae = `ID3D11Texture2D::GetDesc` on a **null** texture in
`ImageEffect::DrawImage`, reached because `CreateBitmap()` ignores `CreateTexture2D`'s HRESULT and
`DrawSurfaceDelegate` caches the null in `g_dataBitmaps`. Memory pressure is the trigger; the missing
failure handling is the defect.

## THE HEADLINE, ADDED 2026-08-28 (read this before the ranking below)

**`EnableSideProcess = 1` beats every fix in this document, combined.**

XWAU can load its resources in a SEPARATE PROCESS, out of the game's 32-bit address space.
XWAU ships it enabled (`Configurator/DefaultConfig/Hooks.ini`). **We disabled it ourselves**
in `b893905` ("win64: strip the win32 sidecar/downscale/VA machinery"), on the theory that
the win64/new-WoW64 move had "removed the entire 32-bit workaround stack".

That theory was wrong, and it is the same confusion that runs through the rest of this file:
new-WoW64 moves **wine's** allocations above 4 GB; the 32-bit game still has 32-bit pointers
and still loads every texture, skin and OPT inside the low 4 GB. Removing the side process
put that load back into the space we then spent two months fighting over.

Measured with `tools/soak` (same harness, same missions, only the flag differing), largest
**contiguous** free run at each mission load:

| mission load | side process ON | OFF | commit ON | commit OFF |
|---|---|---|---|---|
| 1 | 2048 MB | 2048 MB | 974 | 1398 |
| 2 | **1859** | 796 | 1238 | 1977 |
| 3 | **1896** | 653 | 1575 | 1818 |
| 4 | **1896** | 653 | 1552 | 1857 |

Without it the largest free run collapses by load 3 -- the fragmentation signature this whole
document is about. With it, it holds near the top of the range and is stable. Raw data:
`reports/soak-sideprocess-on/`.

Enabled in `installer/common.sh` as of 2026-08-28.

### The other lever, measured the same day: WoW64 mode

`EnableSideProcess` is not the only thing that moves memory out of the game's 4 GB. At the
**first snapshot of a fresh process**, before anything loads:

| | new-WoW64 (GOG) | old-WoW64 (Steam Proton, flag unset) |
|---|---|---|
| `reserve_MB` | **56** | **2400** |
| `free_MB` | 3863 | 1520 |
| `largest_free_MB` | 2048 | 1023 |

In old-WoW64, wine's own 32-bit machinery sits *inside* the game's 4 GB and reserves ~2.35 GB
of it before the game does anything. New-WoW64 moves that above 4 GB. On the old-WoW64 Steam
run, `largest_free_MB` reached **22 MB** after a couple of mission cycles.

So the full ranking of what relieves 32-bit pressure, all measured:

| lever | effect |
|---|---|
| new-WoW64 build/mode | **~2.35 GB** of reservations move out of the 4 GB |
| `EnableSideProcess=1` | **~1.2 GB** more *contiguous* free at mission load |
| `WINEARCH=win64` prefix | ceiling 2 GB -> 4 GB |
| the fixes below | remove self-inflicted contiguous demands; fix two crashes |

New-WoW64's cost is that the game becomes a 64-bit process and needs a matching **64-bit**
codec stack. The standalone path ships one; Proton's container did not cope (no audio,
`aacparse` failure, glibc abort at the end of the intro movie), so it is off on Steam pending
codec work — not because the mode is wrong.

**Verified 2026-08-28:** rendering is correct through the side process -- concourse art and
skins all render as expected (operator-confirmed over several missions).
**Still unverified:** behaviour past 4 mission loads, and the cost of cross-process marshalling. Note the XWAU launcher (`Alliance.EXE`) spawns the player
processes regardless of this flag; it has a `&RunXwaSideProcesses` menu item.

**What this does NOT change:** the fixes below are still correct and still worth upstreaming.
An ignored `HRESULT` that caches a null pointer is a crash however much address space is free.
They are the robustness backstop; the flag is the headline. The ranking below was written
without knowledge of the flag and should be read in that light.

## Low-hanging fruit, ranked by evidence
1. **Null-safety in the concourse hook** (above) — turns a hard crash into a skipped surface.
2. **`TextureSurface::Lock` / `g_colorMapBuffer` demands**: 134 MB contiguous each for a 4096² texture;
   `ClearTextureBuffers()` runs only in the 3D present, so in 2D screens they persist. Freeing them on
   `OnSizeChanged` returns two large holes right when the next load needs them.
3. **Skins pipeline parallelism**: 8 concurrent full-size decodes drive the > 416 MB .NET peak; a
   bounded `WithDegreeOfParallelism` (upstream) or a runtime knob would flatten it.
4. Not fruit: the per-surface CPU texture copies are DirectDraw semantics (the game may re-Lock), and the
   game-owned SRVs cannot be force-freed (upstream already crashed trying).

## Run 4 — with the two fixes (hook `028cec42`, ddraw `4c773e60`)
Peter did rapid enter/exit cycles. **Four mission loads succeeded** (runs 1–3: one or two), 0 cube-face
failures, 0 `[CONCOURSE] CreateTexture2D failed` lines (the null-safety path never even triggered), no
.NET fail-fast. Crash on the fifth load — **inside the game itself** (`xwingalliance+0xcdb12`, write to
`0x2a8`, i.e. through a null pointer) right after wine refused an **85 MB** allocation; the largest free
run at that moment was **85 MB** (alignment loses the rest). 1999 game code does not check `malloc`.

| cycle | used (anon rw) at concourse | load peak | largest free run after |
|---|---|---|---|
| fresh | 545 | — | 2048 MB |
| 1 | 1510 | 1647 | 188 MB |
| 2 | 1541 | 2052 | 117 MB |
| 3 | 1506 | 2256 | 85 MB |
| 4 | — | crash at 85 MB request | — |

Reading: the **steady state does not grow** (cache plateau ~1.5 GB, confirming Peter's reading), the
**load peak grows** each cycle (more transient churn interleaved with survivors), and the **largest free
run shrinks monotonically** — the fragmentation signature. Total free stays > 1.4 GB throughout. The per-
surface CPU texture copies are transient (freed right after the last mip level uploads,
`MipmapSurface.cpp:749`), so they fragment during load without persisting.

**Where this leaves the ceiling:** with ddraw and the hooks made null-safe and their large scratch
blocks released at transitions, the first thing to die is now the game's own large allocation. That is
not reachable from our side without changing game memory behaviour (e.g. keeping the game's per-mission
arenas allocated across missions, or a lower-resolution asset preset). Practical guidance for players:
the install is stable for several sorties; restart the game every few missions on long sessions.

## Allocator-eye measurements (VirtualQuery snapshots from inside the process, runs 5–8)
`/proc` could not tell wine placeholders (free) from app `MEM_RESERVE` (taken). A debug facility in our
ddraw (`VaSnapshot.cpp`, off unless `va_snapshots/enable` exists) now walks `VirtualQuery` over the 4 GB
before/after every concourse↔flight transition, at mission-load start and every 10 s; `vachart.py`
renders a timeline (`va-timeline-run{5,6,8}.png`, tables `va-table-run*.txt`).

**What the space really does (run 5, first mission):** 10 s into the load, `MEM_FREE` fell 1818 → 516 MB
and `MEM_RESERVE` rose 426 → 1265 MB: **17 new blocks, each ~5 MB committed rw + 33–50 MB reserved**,
spread ~64 MB apart across the upper 2 GB — the fingerprint of a .NET GC creating segments for the
skins pipeline's large arrays (8-way PLINQ decode of full-size images in `hook_32bpp_net.UpdateSkins`).
The run died with the GC's own OOM (*"Insufficient memory to continue"*) — no cap set. The timeline
shows these reservations **persist across mission cycles**, slicing the former 2 GB run into permanent
slots; everything afterwards must fit between them. So the "1.4 GB free" from `/proc` was mostly these
reservations: **not free**. The kernel allocator was never at fault.

**Interventions, one at a time:**
| run | change | missions survived | concourse `CreateTexture2D failed` | min largest free run |
|---|---|---|---|---|
| 5 | baseline (fixes 1–2, ddraw 4–5) | 1 (GC OOM) | 175 | 87 MB |
| 6 | `DOTNET_PROCESSOR_COUNT=2` (PLINQ degree 8 → 2) | 7, no crash | **415** (one 57 MB backdrop, every frame) | 52 MB |
| 7 | + `DOTNET_GCSegmentSize=16MB` | 0 — died in first load (151 MB alloc failed) | 0 | — |
| 8 | run-6 env + **banded texture upload** in hook_concourse | 6, no crash | **0** | 100 MB |

Findings: (1) limiting the .NET parallelism removes the GC OOM and roughly halves how many segments get
planted; (2) the single remaining large contiguous demand in the concourse path was self-inflicted —
`CreateTexture2D` with initial data stages the whole 57 MB image; uploading in 2 MB row bands needs no
big hole at all; (3) shrinking GC segments is harmful; (4) ~850 MB of GC segment reservations still
persist across cycles (next candidate: have the hook release them, e.g. a compacting collection after
the skins are handed to the game, plus bounded parallelism upstream).

| 9 | run-8 setup + `hook_32bpp_net` with parallelism 2 in code and `GC.Collect(Aggressive)` after each OPT hand-off | **14, stopped by choice** | 0 | 160 MB (typically ~400) |

**Run 9:** `MEM_RESERVE` at the concourse falls to ~490–550 MB (run 8: 670–930) once the skins are handed
over; the largest free run stays ~400–440 MB across cycles (run 8: 100–186). One wine probe in 14 loads.
The 4338x3299 texture that dominated runs 5–6 is the HD briefing-map icon atlas
(`Frontres/MAPICONS/L*_HD.dat`, LZMA-compressed 32bpp, one sheet per faction colour) — legitimately
needed in the briefing room; only its single-shot upload was the problem.

**Conclusion of the chase.** The Linux allocator was never at fault. The failures were three
self-inflicted contiguous-memory demands on a 32-bit process — an 8-way parallel decode driving .NET
GC segment reservations, a 57 MB single-shot texture upload, and cube maps held across reloads — plus
two missing null checks that turned allocation failures into crashes. All are fixed in our overlays
(`hook_concourse`, `hook_32bpp_net`, `ddraw_effects`) and are upstream-shaped.
