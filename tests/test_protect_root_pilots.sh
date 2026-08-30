#!/usr/bin/env bash
# Proves xwau_protect_root_pilots breaks the root-vs-UserData pilot collision before
# the XWAU payload's root->UserData migration can clobber the pilot the user flies.
# Regression: a real Steam reinstall (2026-08-30) replaced an active 2026-08-29 pilot
# with its stale June namesake from the game root.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
. "$REPO/installer/common.sh"

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
G="$TMP/game"; P="$G/UserData/XWAU/Pilot"; mkdir -p "$P"

pass=0; fail=0
ck() { if [ "$1" = "$2" ]; then echo "PASS: $3"; pass=$((pass+1)); else echo "FAIL: $3 (got '$1' want '$2')"; fail=$((fail+1)); fi; }

mk() { printf '%s' "$2" > "$1"; touch -d "$3" "$1"; }

# 1) stale root pilot + newer UserData pilot  -> root is hidden, UserData untouched
mk "$G/Peter0.plt"  ROOT-JUNE     '2026-06-06 00:57'
mk "$P/Peter0.plt"  USERDATA-AUG  '2026-08-29 21:00'
# 2) newer root pilot + older UserData pilot  -> root migrates, UserData copy kept aside
mk "$G/Ace0.plt"    ROOT-NEW      '2026-08-29 21:00'
mk "$P/Ace0.plt"    USERDATA-OLD  '2026-06-06 00:57'
# 3) identical bytes -> nothing to do (plain migration)
mk "$G/Same0.plt"   SAME          '2026-06-06 00:57'
mk "$P/Same0.plt"   SAME          '2026-08-29 21:00'
# 4) root-only pilot (the normal first-install case) -> left alone to migrate
mk "$G/Solo0.plt"   ROOT-ONLY     '2026-06-06 00:57'
# 5) case-insensitive: the game ships .PLT names too
mk "$G/Wedge0.PLT"  ROOT-JUNE     '2026-06-06 00:57'
mk "$P/Wedge0.PLT"  USERDATA-AUG  '2026-08-29 21:00'

out="$(xwau_protect_root_pilots "$G")"; rc=$?
ck "$rc" "0" "helper succeeds"

# 1) the live pilot survives and the stale root copy is preserved, not deleted
ck "$(cat "$P/Peter0.plt")"        "USERDATA-AUG" "live UserData pilot untouched"
ck "$(cat "$G/Peter0.plt.root-bak")" "ROOT-JUNE"  "stale root pilot kept as .root-bak"
ck "$([ -e "$G/Peter0.plt" ] && echo yes || echo no)" "no" "stale root pilot no longer migratable"

# 2) the newer root pilot still migrates, but the UserData copy is not lost
ck "$(cat "$G/Ace0.plt")"          "ROOT-NEW"     "newer root pilot left in place to migrate"
ck "$(cat "$P/Ace0.plt.userdata-bak")" "USERDATA-OLD" "older UserData pilot kept as .userdata-bak"

# 3) + 4) no needless churn
ck "$([ -e "$G/Same0.plt" ] && echo yes || echo no)" "yes" "identical pilot left alone"
ck "$([ -e "$G/Same0.plt.root-bak" ] && echo yes || echo no)" "no" "identical pilot makes no backup"
ck "$([ -e "$G/Solo0.plt" ] && echo yes || echo no)" "yes" "root-only pilot left alone"

# 5) case-insensitive match
ck "$(cat "$P/Wedge0.PLT")"        "USERDATA-AUG" "live .PLT pilot untouched"
ck "$([ -e "$G/Wedge0.PLT.root-bak" ] && echo yes || echo no)" "yes" ".PLT root copy kept as .root-bak"

# a second run must be a no-op (idempotent: no .root-bak.root-bak)
xwau_protect_root_pilots "$G" >/dev/null
ck "$([ -e "$G/Peter0.plt.root-bak.root-bak" ] && echo yes || echo no)" "no" "second run is a no-op"

# no pilot content is ever destroyed: every original body still exists somewhere
for want in ROOT-JUNE USERDATA-AUG ROOT-NEW USERDATA-OLD SAME ROOT-ONLY; do
    ck "$(grep -rl "^$want\$" "$G" | wc -l | tr -d ' ' | sed 's/^0$/missing/;s/^[1-9].*/found/')" "found" "content '$want' survives"
done

echo; echo "protect_root_pilots: $pass passed, $fail failed"
[ "$fail" = 0 ]
