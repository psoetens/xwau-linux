#!/usr/bin/env bash
# Proves xwau_write_manifest carries the recorded XWAU zip paths forward when a run
# passes none (a --skip-xwau resume), while every other option stays last-run-wins.
# Regression: a resumed install blanked xwau_full/xwau_upd and the next --reinstall
# died with "XWAU Full zip not found: <unset>" (reports/v0.6-release-check.md, F5).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
. "$REPO/installer/common.sh"

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
G="$TMP/game"; mkdir -p "$G"

pass=0; fail=0
ck() { if [ "$1" = "$2" ]; then echo "PASS: $3"; pass=$((pass+1)); else echo "FAIL: $3 (got '$1' want '$2')"; fail=$((fail+1)); fi; }
key() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get(sys.argv[2],"<missing>"))' "$G/.xwau-install.json" "$1"; }

# first install: everything recorded
xwau_write_manifest "$G" variant=standalone release_tag=v0.6.0 \
    xwau_full=/zips/Full.zip xwau_upd=/zips/UPD.zip ratio=2 preset=High resolution=1920x1080 >/dev/null
ck "$(key xwau_full)"   "/zips/Full.zip" "first install records the Full zip"
ck "$(key resolution)"  "1920x1080"      "first install records the resolution"

# resume with --skip-xwau: no zip paths passed -> the recorded ones must survive
xwau_write_manifest "$G" variant=standalone release_tag=v0.6.0 \
    xwau_full= xwau_upd= ratio=2 preset=High resolution= >/dev/null
ck "$(key xwau_full)"   "/zips/Full.zip" "resume keeps the recorded Full zip"
ck "$(key xwau_upd)"    "/zips/UPD.zip"  "resume keeps the recorded UPD zip"
ck "$(key resolution)"  ""               "other options stay last-run-wins (resolution cleared)"
ck "$(key preset)"      "High"           "explicitly passed options still land"

# an explicitly passed new path still wins over the recorded one
xwau_write_manifest "$G" variant=standalone xwau_full=/moved/Full.zip xwau_upd= >/dev/null
ck "$(key xwau_full)"   "/moved/Full.zip" "a new zip path overrides the recorded one"
ck "$(key xwau_upd)"    "/zips/UPD.zip"   "the untouched zip path still carries forward"

# no prior manifest: empty stays empty, no crash
rm -f "$G/.xwau-install.json"
xwau_write_manifest "$G" variant=steam xwau_full= xwau_upd= >/dev/null
ck "$(key xwau_full)"   ""       "no prior manifest: empty stays empty"
ck "$(key variant)"     "steam"  "no prior manifest: other keys written"

# a corrupt manifest must not abort the install
printf 'not json' > "$G/.xwau-install.json"
xwau_write_manifest "$G" variant=steam xwau_full=/zips/Full.zip xwau_upd= >/dev/null
ck "$?"                 "0"               "corrupt manifest is tolerated"
ck "$(key xwau_full)"   "/zips/Full.zip"  "corrupt manifest is rewritten"

echo; echo "manifest_carry: $pass passed, $fail failed"
[ "$fail" = 0 ]
