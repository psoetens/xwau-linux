#!/usr/bin/env python3
# Classify the low-4GB mappings of the 32-bit game (VA + RSS per class) every 5 s.
import time, subprocess, os, re, collections
LIMIT = 1 << 32
OUT = os.path.expanduser("~/xwa-memclass.csv")
TOP = os.path.expanduser("~/xwa-memclass-top.txt")
GAME = os.path.expanduser("~/src/GOG/app").lower()
CLASSES = ["nvidia_dev","file_game","file_winepe","file_hostso","file_other",
           "anon_reserved","anon_rw","anon_other","total"]
def pick_pid():
    c = subprocess.run(["pgrep","-f","XWINGALLIANCE.EXE"],capture_output=True,text=True).stdout.split()
    best, pid = -1, None
    for p in c:
        try:
            tot = 0
            for l in open(f"/proc/{p}/maps"):
                a = l.split()[0]; s,e = (int(x,16) for x in a.split("-"))
                if s < LIMIT: tot += min(e,LIMIT)-s
            if tot > best: best, pid = tot, p
        except Exception: pass
    return pid
def classify(perms, path):
    if path.startswith("/dev/nvidia"): return "nvidia_dev"
    if path.startswith("/"):
        pl = path.lower()
        if pl.startswith(GAME): return "file_game"
        if pl.endswith((".dll",".exe")) or "/drive_c/" in pl or "/lib/wine/" in pl: return "file_winepe"
        if ".so" in pl: return "file_hostso"
        return "file_other"
    if perms.startswith("---"): return "anon_reserved"
    if perms.startswith("rw"): return "anon_rw"
    return "anon_other"
def sample(pid):
    va = collections.Counter(); rss = collections.Counter(); n = collections.Counter()
    hist = collections.Counter()  # region-size buckets (log2 MB) for anon
    big = []  # (size, start, perms, class) for anon regions >= 32MB
    cur = None
    for l in open(f"/proc/{pid}/smaps"):
        m = re.match(r"^([0-9a-f]+)-([0-9a-f]+) (\S+) \S+ \S+ \S+\s*(.*)$", l)
        if m:
            s,e = int(m.group(1),16), int(m.group(2),16)
            if s >= LIMIT: cur = None; continue
            e = min(e, LIMIT); cls = classify(m.group(3), m.group(4).strip())
            cur = cls; va[cls] += e-s; n[cls] += 1
            if cls.startswith("anon"):
                mb = (e-s)/2**20; b = 0 if mb < 1 else min(int(mb).bit_length(), 12)
                hist[b] += 1
                if e-s >= 32<<20: big.append((e-s, s, m.group(3), cls))
        elif cur and l.startswith("Rss:"):
            rss[cur] += int(l.split()[1]) * 1024
    va["total"] = sum(v for k,v in va.items() if k != "total")
    rss["total"] = sum(v for k,v in rss.items() if k != "total")
    return va, rss, n, hist, big
with open(OUT,"w") as f:
    f.write("elapsed_s,pid," + ",".join(f"{c}_vaMB,{c}_rssMB,{c}_n" for c in CLASSES) +
            ",anonhist_lt1MB,anonhist_1-2,2-4,4-8,8-16,16-32,32-64,64-128,128-256,256-512,512-1024,1-2GB,2GB+\n")
t0 = time.time()
while True:
    try:
        pid = pick_pid()
        if pid:
            va, rss, n, hist, big = sample(pid)
            with open(TOP,"a") as f:
                f.write("t=%d " % (time.time()-t0) + " ".join("%08x:%dMB:%s" % (b[1], b[0]>>20, b[2]) for b in sorted(big, reverse=True)[:14]) + "\n")
            row = [f"{int(time.time()-t0)}", pid]
            for c in CLASSES:
                row += [f"{va[c]/2**20:.1f}", f"{rss[c]/2**20:.1f}", str(n[c])]
            row += [str(hist[b]) for b in range(13)]
            with open(OUT,"a") as f: f.write(",".join(row)+"\n")
    except Exception:
        pass
    time.sleep(5)
