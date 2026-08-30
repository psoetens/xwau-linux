#!/usr/bin/env bash
# pilot-snapshot.sh — snapshot this dev station's XWA pilots into local/pilots/,
# a SEPARATE git tree that is never pushed to GitHub (see local/README.md).
#
# Run it BEFORE every installer run. XWAU's own payload install migrates pilots
# from the game root into UserData/XWAU/Pilot/ and can overwrite same-named files
# (see reports/v0.6-release-check.md, F1) — this vault is the belt-and-braces copy.
#
#   tools/pilot-snapshot.sh                 # snapshot both variants, commit
#   tools/pilot-snapshot.sh "before steam --reinstall"   # with a commit note
#
# Restoring is deliberately manual: pick the file out of local/pilots/<variant>/
# (or `git -C local log`/`git -C local show`) and copy it back yourself.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
VAULT="$REPO/local"
NOTE="${1:-}"

. "$REPO/installer/common.sh"

# Game dirs come from the installers' own resolver: the install registry, by
# variant (it prints diagnostics on stderr, the dir on stdout). Either may be absent.
gog_dir()   { xwau_resolve_reinstall_dir "" standalone 2>/dev/null || true; }
steam_dir() { xwau_resolve_reinstall_dir "" steam 2>/dev/null || xwau_locate_game 2>/dev/null || true; }

snap_one() {  # $1=variant $2=game dir
    local variant="$1" game="$2" n=0
    local dst="$VAULT/pilots/$variant"
    [ -n "$game" ] && [ -d "$game" ] || { echo "  $variant: no game dir — skipped"; return 0; }
    mkdir -p "$dst/UserData/XWAU/Pilot"
    printf '%s\n' "$game" > "$dst/GAME-DIR.txt"
    # UserData pilots (the live ones), root *.plt (pre-migration copies), pilot.bak,
    # and config.cfg — the files an install/uninstall can move, merge or clobber.
    if [ -d "$game/UserData/XWAU/Pilot" ]; then
        while IFS= read -r f; do
            cp -a "$f" "$dst/UserData/XWAU/Pilot/"; n=$((n+1))
        done < <(find "$game/UserData/XWAU/Pilot" -maxdepth 1 -type f)
    fi
    shopt -s nullglob nocaseglob
    local f
    for f in "$game"/*.plt "$game"/*.plt.*bak "$game"/pilot.bak "$game"/config.cfg; do
        cp -a "$f" "$dst/"; n=$((n+1))
    done
    shopt -u nullglob nocaseglob
    echo "  $variant: $n file(s) from $game"
}

[ -d "$VAULT/.git" ] || { echo "no vault at $VAULT (see local/README.md)" >&2; exit 1; }

echo "Snapshotting pilots into $VAULT/pilots"
snap_one gog   "$(gog_dir)"
snap_one steam "$(steam_dir)"

cd "$VAULT"
git add -A
if git diff --cached --quiet; then
    echo "no pilot changes since the last snapshot — nothing committed"
else
    msg="pilots: snapshot $(date -u '+%Y-%m-%d %H:%M:%SZ')"
    [ -n "$NOTE" ] && msg="$msg — $NOTE"
    git -c user.name="pilot-snapshot" -c user.email="pilot-snapshot@localhost" commit -q -m "$msg"
    echo "committed: $(git log -1 --format='%h %s')"
fi
