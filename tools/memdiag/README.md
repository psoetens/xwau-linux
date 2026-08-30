# tools/memdiag — measuring the 32-bit address space of XWA under wine

Built during the 2026-08 memory investigation (see `reports/memory-pressure-review.md`). XWA is a
32-bit LAA process; crashes after a few mission cycles were **fragmentation of its 4 GB address space**
by self-inflicted contiguous-memory demands — not the Linux allocator and not a game leak.

## Two views — and why you need the second
- **Kernel view** (`/proc/<pid>/maps`, `smaps`): `memclass.py`, `freeruns.py`, `freeloop.sh`. Quick, no
  rebuild. **Caveat:** wine's PROT_NONE *placeholders* (free to the app) and application `MEM_RESERVE`
  (not free) look identical here. Fine for trends; do not draw conclusions about "free" from it.
- **Allocator view** (`VirtualQuery` from inside the process): the debug facility `VaSnapshot.cpp` in our
  ddraw fork (`external/xwa_ddraw_d3d11`, branch `cubemap-fix`). Off by default; create the marker file
  `va_snapshots/enable` in the game dir and run a ddraw built with it. Writes `va_snapshots/va_<seq>_<tag>.txt`
  before/after every concourse↔flight transition (`pre_resize`/`post_resize`), at `mission_load`, and every
  10 s (`tick`). `vachart.py` turns a snapshot dir into a table and a timeline PNG (one row per snapshot,
  1 px per MB: black FREE, dark red RESERVE, red COMMIT rw, orange rwx heap, blue DLL images).

## Tools
| tool | what | usage |
|---|---|---|
| `memclass.py` | every 5 s: low-4 GB mappings classified (nvidia/file/anon reserved/rw) with VA+RSS, size histogram, top anon regions | `python3 memclass.py` → `~/xwa-memclass.csv`, `~/xwa-memclass-top.txt` (finds the game pid itself) |
| `freeruns.py` | largest contiguous free runs (gaps + PROT_NONE) below 4 GB for one pid | `python3 freeruns.py <pid>` |
| `freeloop.sh` | runs `freeruns.py` every 5 s while the game lives | `./freeloop.sh` → `~/xwa-freeruns.log` |
| `vachart.py` | table + timeline PNG from VirtualQuery snapshots | `python3 vachart.py <snapshot_dir> out.png` |
| `resolve_rva.py` | wine backtrace `module+0xRVA` → function, via the MSVC `.map` of the same build | `python3 resolve_rva.py ddraw.map 0xb028c` |
| `datimage2png.py` | decode a Format-25 (LZMA 32bpp) XWA DAT image to PNG + report its used bounding box | `python3 datimage2png.py Frontres/MAPICONS/LGRN_4_HD.dat out.png` |

## Test protocol that worked
1. Launch with `WINEDEBUG=+debugstr` redirected to a log (the ddraw/hook `[DBG]`/`[CONCOURSE]`/`[CUBE]` lines
   are the ground truth for what failed; wine's `err:virtual:allocate_virtual_memory out of memory` lines
   also fire on allocator *probes* — count them, don't trust them alone).
2. Start `memclass.py` and/or the snapshot build; play concourse → mission → exit → concourse repeatedly.
3. **One variable per run.** Archive the snapshot dir and the log per run; compare with `vachart.py`.
4. When a NativeAOT hook is rebuilt, check the DLL size: ~2–3 MB is native, 34–56 KB is the IL stub
   (plain `msbuild` writes the AOT output to `bin\Release\net9.0\win-x86\publish\`).

## Env knobs tested (NativeAOT hooks read `DOTNET_*`)
- `DOTNET_PROCESSOR_COUNT=2` — safe; bounded the skin decode to 2-way. Now also in code (hook_32bpp_net).
- `DOTNET_GCHeapHardLimit`, `DOTNET_GCSegmentSize=16MB` — **crash** the skins hook. Don't.
- `DOTNET_GCConfigLogEnabled` — not honoured by NativeAOT (no file written).
