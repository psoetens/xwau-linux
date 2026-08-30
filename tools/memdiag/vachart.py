#!/usr/bin/env python3
"""Summarise + chart VirtualQuery snapshots (va_snapshots/va_*.txt).
usage: vachart.py <dir> [out.png] [--px-per-mb N]
Rows = snapshots (chronological), columns = address 0..4GB, colour by state:
  black = FREE, dark red = RESERVE(private), red = COMMIT private rw, orange = COMMIT private rwx (exec heap),
  blue = image (DLLs/EXE), green = mapped (files/shared), white = COMMIT other.
"""
import sys, os, re, glob, subprocess
d = sys.argv[1]; out = sys.argv[2] if len(sys.argv) > 2 and not sys.argv[2].startswith("--") else None
pxmb = 1
if "--px-per-mb" in sys.argv: pxmb = int(sys.argv[sys.argv.index("--px-per-mb")+1])
files = sorted(glob.glob(os.path.join(d, "va_*.txt")), key=lambda f: int(re.search(r"va_(\d+)_", f).group(1)))
W = 4096 * pxmb; rows = []
print("%-5s %-13s %8s %8s %8s %8s %8s %6s" % ("seq","tag","tick_s","free_MB","lgFree","commit","reserve","regs"))
def color(state, prot, typ):
    if state == "FREE": return (0,0,0)
    if typ == "image": return (60,120,255)
    if typ == "mapped": return (60,200,90)
    if state == "RESERVE": return (120,20,20)
    p = int(prot, 16) & 0xff
    if p in (0x40, 0x80): return (255,160,30)      # PAGE_EXECUTE_READWRITE / WRITECOPY (exec heap)
    if p in (0x04, 0x08): return (230,40,40)       # PAGE_READWRITE
    return (230,230,230)
for f in files:
    seq, tag = re.search(r"va_(\d+)_(.+)\.txt$", os.path.basename(f)).groups()
    row = bytearray(W*3); tick = "?"; summ = {}
    for l in open(f):
        if l.startswith("# tick_ms="): tick = str(int(re.search(r"tick_ms=(\d+)", l).group(1))//1000)
        elif l.startswith("# summary"):
            summ = dict(kv.split("=") for kv in l.split()[2:])
        elif l[0] != "#":
            base, size, state, prot, typ = l.split()
            b = int(base,16); s = int(size,16); c = color(state, prot, typ)
            x0 = (b * W) >> 32; x1 = max(x0+1, ((b+s) * W) >> 32)
            for x in range(x0, min(x1, W)): row[x*3:x*3+3] = bytes(c)
    rows.append(row)
    print("%-5s %-13s %8s %8s %8s %8s %8s %6s" % (seq, tag[:13], tick, summ.get("free_MB","?"), summ.get("largest_free_MB","?"), summ.get("commit_MB","?"), summ.get("reserve_MB","?"), summ.get("regions","?")))
if out and rows:
    H = 6  # px per row
    ppm = os.path.splitext(out)[0] + ".ppm"
    with open(ppm, "wb") as fh:
        fh.write(b"P6 %d %d 255\n" % (W, len(rows)*H))
        for r in rows:
            for _ in range(H): fh.write(bytes(r))
    subprocess.run(["convert", ppm, "-scale", "%dx%d!" % (min(W, 2048), len(rows)*H*2), out], check=False)
    os.remove(ppm); print("chart:", out, "(x = 0..4GB left->right; each row = one snapshot, top = first)")
