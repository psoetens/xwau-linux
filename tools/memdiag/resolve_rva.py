#!/usr/bin/env python3
"""Resolve wine backtrace offsets ("module+0xRVA") to symbols using the MSVC linker .map of that build.
usage: resolve_rva.py ddraw.map 0xb028c 0xb2eee ...
The .map must come from the SAME build as the running DLL (CI uploads ddraw.map/.pdb next to ddraw.dll).
"""
import sys, re, bisect
lines = open(sys.argv[1], encoding="utf-8", errors="replace").read().splitlines()
base = next(int(m.group(1), 16) for l in lines[:60] for m in [re.search(r"Preferred load address is\s+([0-9A-Fa-f]+)", l)] if m)
pat = re.compile(r"^\s*([0-9A-Fa-f]{4}):([0-9A-Fa-f]{8})\s+(\S+)\s+([0-9A-Fa-f]{8})\s+(\S*)\s*(.*)$")
syms = sorted((int(m.group(4), 16) - base, m.group(3), m.group(6).strip()) for l in lines for m in [pat.match(l)] if m)
keys = [s[0] for s in syms]
for a in sys.argv[2:]:
    rva = int(a, 16); i = bisect.bisect_right(keys, rva) - 1
    print(f"RVA 0x{rva:06x} -> {syms[i][1]} (+0x{rva - syms[i][0]:x})   [{syms[i][2]}]")
