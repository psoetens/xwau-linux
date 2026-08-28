#!/usr/bin/env python3
# Largest contiguous FREE runs below 4GB, treating unmapped gaps AND anonymous PROT_NONE placeholders as free.
import sys; L=1<<32
pid=sys.argv[1]; spans=[]
for l in open(f"/proc/{pid}/maps"):
    p=l.split(); s,e=(int(x,16) for x in p[0].split("-"))
    if s>=L: continue
    e=min(e,L); anon=len(p)<6 or not p[5].startswith("/")
    free = anon and p[1].startswith("---")
    spans.append((s,e,free))
spans.sort(); runs=[]; cur_s=0; cur=0; prev=0
def flush(a,b):
    if b>a: runs.append((b-a,a))
for s,e,free in spans:
    if s>prev: cur+= s-prev            # gap
    if free: cur+= e-s
    else:
        flush(s-cur, s) if cur else None; cur=0
    prev=e
if prev<L: cur+=L-prev
flush(L-cur,L) if cur else None
runs.sort(reverse=True)
tot=sum(r[0] for r in runs)
print(f"free total={tot>>20}MB in {len(runs)} runs; >=64MB:{sum(1 for r in runs if r[0]>=64<<20)} >=36MB:{sum(1 for r in runs if r[0]>=36<<20)} >=16MB:{sum(1 for r in runs if r[0]>=16<<20)}")
print("largest:", ", ".join(f"{sz>>20}MB@{a:08x}" for sz,a in runs[:8]))
