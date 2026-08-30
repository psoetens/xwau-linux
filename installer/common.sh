#!/bin/bash
# common.sh — shared logic for the win64 XWAU-on-Linux installers
# (install-xwau-steam.sh = Proton; install-xwau-linux.sh = Kron4ek standalone).
# Source this; call the xwau_* functions. Pure functions (args, no hidden globals)
# except the log helpers. Branch: win64.

# ---- logging (define once) ----
if ! declare -F log >/dev/null; then
    log()  { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
    warn() { printf '\033[33mWARNING: %s\033[0m\n' "$*"; }
    die()  { printf '\033[31mERROR: %s\033[0m\n' "$*" >&2; exit 1; }
fi

# ---- host fonts check (both installers need the same fonts) ----
xwau_check_fonts() {
    if command -v fc-list >/dev/null; then
        # NB: capture once and match via here-string — do NOT pipe into `grep -q`.
        # Under `set -o pipefail`, grep -q closes the pipe on first match, fc-list
        # gets SIGPIPE, and the pipeline reports failure => spurious "not found"
        # warning even when the font IS present.
        local fonts; fonts="$(fc-list)"
        /usr/bin/grep -qi "DejaVu Sans"    <<<"$fonts" || warn "font 'DejaVu Sans' not found — install dejavu fonts (HUD text blank without it)"
        /usr/bin/grep -qi "Liberation Mono" <<<"$fonts" || warn "font 'Liberation Mono' not found — install liberation fonts (concourse text blank without it)"
    else
        warn "fc-list not found — cannot verify fonts (DejaVu Sans + Liberation Mono required)"
    fi
}

# ---- candidate Steam roots (native + Flatpak + Snap), existing ones, deduped ----
# Steam may be a native install, a Flatpak (com.valvesoftware.Steam), or a Snap —
# each keeps an entirely separate root, so a host with Flatpak Steam has NO real
# ~/.local/share/Steam. Emit each REAL Steam root once (realpath-deduped so the
# ~/.steam/root symlink doesn't double a native root), native first. Used by
# xwau_locate_game, xwau_stage_leaf, and the Steam installer's STEAM_ROOT default.
# A root only qualifies if it has steamapps/libraryfolders.vdf — mere directory
# existence is NOT enough: our OWN standalone installer drops a GE-Proton donor in
# ~/.local/share/Steam/compatibilitytools.d, creating a decoy dir on Flatpak/Snap
# hosts that would otherwise shadow the real (Flatpak) root as STEAM_ROOT.
xwau_steam_roots() {
    local d rp seen=""
    for d in "$HOME/.local/share/Steam" \
             "$HOME/.steam/root" \
             "$HOME/.steam/steam" \
             "$HOME/.var/app/com.valvesoftware.Steam/.local/share/Steam" \
             "$HOME/snap/steam/common/.local/share/Steam"; do
        [ -f "$d/steamapps/libraryfolders.vdf" ] || continue
        rp="$(cd "$d" 2>/dev/null && pwd -P)" || rp="$d"
        case " $seen " in *" $rp "*) continue ;; esac
        seen="$seen $rp"
        echo "$rp"
    done
}

# ---- locate the Steam X-Wing Alliance dir (echoes the path) ----
xwau_locate_game() {
    local root vdf lib cand
    while IFS= read -r root; do
        vdf="$root/steamapps/libraryfolders.vdf"
        [ -f "$vdf" ] || continue
        while IFS= read -r lib; do
            cand="$lib/steamapps/common/Star Wars X-Wing Alliance"
            if [ -f "$cand/xwingalliance.exe" ] || [ -f "$cand/XWINGALLIANCE.EXE" ]; then
                echo "$cand"; return 0
            fi
        done < <(/usr/bin/grep -oP '"path"\s+"\K[^"]+' "$vdf")
    done < <(xwau_steam_roots)
    return 1
}

# ---- install registry (so --reinstall/--remove reuse the dir, not re-detect) ----
# A newline list of absolute game dirs we've installed into, at
# ${XDG_STATE_HOME:-~/.local/state}/xwau-linux/installs. GOG installs are never
# auto-detectable (xwau_locate_game is Steam-only), so without this a GOG
# --reinstall would wrongly fall through to the Steam copy.
xwau_registry_file() { echo "${XDG_STATE_HOME:-$HOME/.local/state}/xwau-linux/installs"; }
xwau_registry_add() {  # $1=game dir
    local game abs reg
    abs="$(cd "$1" 2>/dev/null && pwd -P)" || return 0   # best-effort; never fail an install
    reg="$(xwau_registry_file)"; mkdir -p "$(dirname "$reg")" 2>/dev/null || return 0
    [ -f "$reg" ] && grep -qxF "$abs" "$reg" && return 0
    printf '%s\n' "$abs" >> "$reg"
}
xwau_registry_list() {  # prints existing registered dirs (that still exist), one per line
    local reg line; reg="$(xwau_registry_file)"; [ -f "$reg" ] || return 0
    while IFS= read -r line; do [ -n "$line" ] && [ -d "$line" ] && echo "$line"; done < "$reg"
}
xwau_registry_del() {  # $1=game dir — drop it (called on --remove so no stale entry)
    local abs reg tmp; reg="$(xwau_registry_file)"; [ -f "$reg" ] || return 0
    abs="$(cd "$1" 2>/dev/null && pwd -P)" || abs="$1"
    tmp="$(mktemp)"; grep -vxF "$abs" "$reg" > "$tmp" 2>/dev/null || true; mv "$tmp" "$reg"
}

# ---- resolve the game dir for --reinstall / --remove ----
# Variant-aware so a machine with BOTH a GOG (standalone) and a Steam install
# reuses the RIGHT one per installer. Order: explicit --game-dir > registry
# entries whose manifest variant == the caller's variant (exactly one) > locate.
# On >=2 same-variant entries, lists them and fails (caller should die → pass
# --game-dir). Echoes the chosen dir; diagnostics to stderr. $1=explicit dir
# (may be empty), $2=variant ("standalone" | "steam").
xwau_resolve_reinstall_dir() {  # $1=explicit game dir (may be empty)  $2=variant
    local explicit="$1" want="$2" d v; local matches=()
    if [ -n "$explicit" ]; then echo "$explicit"; return 0; fi
    while IFS= read -r d; do
        [ -n "$d" ] || continue
        v="$(/usr/bin/grep -oP '"variant"\s*:\s*"\K[^"]+' "$d/.xwau-install.json" 2>/dev/null || true)"
        [ "$v" = "$want" ] && matches+=("$d")
    done < <(xwau_registry_list)
    if [ "${#matches[@]}" = 1 ]; then
        echo "    (reusing the recorded $want install dir: ${matches[0]})" >&2
        echo "${matches[0]}"; return 0
    elif [ "${#matches[@]}" -ge 2 ]; then
        warn "multiple $want installs recorded — pass --game-dir to choose one:"
        printf '      %s\n' "${matches[@]}" >&2
        return 1
    fi
    xwau_locate_game   # none recorded for this variant: fall back to auto-detect
}

# ---- Steam-library guard (standalone installer must not adopt a Steam dir) ----
# The standalone (Kron4ek) stack has no business overwriting a Steam/Proton
# install; that's install-xwau-steam.sh's job. Refuse any …/steamapps/common/…
# path however it was resolved (auto-detect OR --game-dir).
xwau_refuse_steam_dir() {  # $1=game dir
    case "$1" in
        */steamapps/common/*)
            die "that game dir is a Steam install:
    $1
  The standalone installer is for GOG/other (non-Steam) copies. For Steam use:
    ./install-xwau-steam.sh
  Or pass --game-dir pointing at a non-Steam copy (e.g. an innoextracted GOG app/)." ;;
    esac
}

# ---- vanilla backup (restore point) ----
xwau_vanilla_backup() {
    local game="$1"
    if [ -d "$game.vanilla" ]; then
        log "Vanilla backup already exists: $game.vanilla"
    elif [ -f "$game/Hooks.ini" ] || [ -f "$game/ddraw_effects.dll" ]; then
        warn "game dir already has XWAU files and no .vanilla backup exists — skipping backup"
    else
        log "Backing up vanilla game dir (restore point — Steam Verify would destroy the mod)"
        cp -a "$game" "$game.vanilla"
    fi
}

# ---- XWAU 2025 payload replay ----
# xwau_payload_replay SCRIPT_DIR GAME USERPROFILE WORK XWAU_FULL XWAU_UPD RATIO PRESET
xwau_payload_replay() {
    local script_dir="$1" game="$2" userprofile="$3" work="$4" full="$5" upd="$6" ratio="$7" preset="$8"
    if [ -f "$game/Hooks.ini" ]; then
        log "XWAU 2025 already installed (Hooks.ini present)"; return 0
    fi
    [ -n "$full" ] && [ -f "$full" ] || die "pass --xwau-full /path/XWAU2025_Full_1.0.0.zip (download from xwaupgrade.com)"
    [ -n "$upd" ]  && [ -f "$upd" ]  || die "pass --xwau-upd /path/XWAU2025_UPD_1.1.0.zip (download from xwaupgrade.com)"
    log "Unpacking XWAU distribution zips"
    mkdir -p "$work/payloads/full" "$work/payloads/upd"
    unzip -o -q "$full" -d "$work/payloads/full"
    unzip -o -q "$upd"  -d "$work/payloads/upd"
    log "Installing XWAU 2025 (payload replay; ratio=$ratio preset=$preset)"
    mkdir -p "$userprofile"
    if python3 "$script_dir/installer/xwau_payload_install.py" "$game" "$userprofile" \
            "$work/payloads" --ratio "$ratio" --preset "$preset"; then
        # Success: the payload now lives in the game dir, so the extracted scratch
        # (a full second ~6.6G copy) is pure transience — drop it. Set
        # XWAU_KEEP_PAYLOADS=1 to keep it (avoids re-unzipping when iterating).
        if [ -n "${XWAU_KEEP_PAYLOADS:-}" ]; then
            echo "    kept scratch payloads (XWAU_KEEP_PAYLOADS set): $work/payloads"
        else
            rm -rf "$work/payloads"
            echo "    cleaned up scratch payloads: $work/payloads"
        fi
    else
        local rc=$?
        warn "payload install failed (rc=$rc) — keeping $work/payloads for debugging"
        return "$rc"
    fi
}

# ---- official upstream Linux binary patch (the DEFAULT source) ----
# The XWAU team publishes native (NativeAOT, no .NET/mono) Linux binaries as
# XWAU2025_Linux.zip; extracting it over the installed mod is the supported path.
# We pin the release + sha256 so installs are reproducible.
XWAU_LINUX_URL="https://github.com/morallo/xwa_ddraw_d3d11/releases/download/20260808_linux/XWAU2025_Linux.zip"
XWAU_LINUX_SHA256="6054fc65915ce0145b7ae44d8154f5bd0fa26b6da08cadde4f4735673c3b5ba6"

# xwau_install_official_linux GAME WORK
# Download (cached, checksum-verified) + extract XWAU2025_Linux.zip over the game
# dir, then remove Windows-cased duplicates so only the Linux-zip copies remain
# (Linux is case-sensitive; the mod ships e.g. TGSMUSH.dll while the zip ships
# TGSMUSH.DLL — both would otherwise coexist and the wrong one could load).
xwau_install_official_linux() {
    local game="$1" work="${2:-$HOME/.cache/xwau-linux-install}"
    local zip="$work/XWAU2025_Linux.zip"
    mkdir -p "$work"
    if [ -f "$zip" ] && [ "$(sha256sum "$zip" | awk '{print $1}')" = "$XWAU_LINUX_SHA256" ]; then
        log "Using cached official XWAU2025_Linux.zip"
    else
        log "Downloading official XWAU2025_Linux.zip (native XWAU binaries)"
        curl -fL -o "$zip" "$XWAU_LINUX_URL" || { rm -f "$zip"; die "download failed: $XWAU_LINUX_URL"; }
        [ "$(sha256sum "$zip" | awk '{print $1}')" = "$XWAU_LINUX_SHA256" ] \
            || { rm -f "$zip"; die "XWAU2025_Linux.zip checksum mismatch (expected $XWAU_LINUX_SHA256)"; }
    fi
    log "Applying official Linux binaries over the game dir"
    # Extract to a staging dir first so we can enumerate the exact names it ships.
    local stage; stage="$(mktemp -d)"
    unzip -oq "$zip" -d "$stage" || { rm -rf "$stage"; die "failed to extract XWAU2025_Linux.zip"; }
    # For every file the zip provides, drop any same-name-different-case sibling in
    # the target dir BEFORE copying, so the Linux copy is the only one present.
    ( cd "$stage" && find . -type f -printf '%P\n' ) | while IFS= read -r rel; do
        local dir base tgtdir keep
        dir="$(dirname "$rel")"; base="$(basename "$rel")"
        tgtdir="$game/$dir"; mkdir -p "$tgtdir"
        # remove case-variant duplicates (but not the exact target name)
        find "$tgtdir" -maxdepth 1 -iname "$base" ! -name "$base" -type f -delete 2>/dev/null || true
        cp -f "$stage/$rel" "$tgtdir/$base"
    done
    rm -rf "$stage"
    echo "    installed official XWAU2025_Linux.zip binaries"
}

# ---- bundled payload overlays — OUR fixes over the upstream binaries ----
# Both binary sources (official XWAU2025_Linux.zip and our --our-binaries release)
# ship stock upstream binaries that have Linux/ultrawide bugs we've since fixed:
#   hook_concourse.dll  — HD concourse 2D anchored to a 16:9 slab / clipped past 16:9
#                         (e.g. 3440×1440); fixed in xwa_hook_concourse ImageEffect.
#   ddraw_effects.dll   — NULL ID3D11Texture2D::GetDesc crash on the concourse↔3D
#                         transition; fixed by a build of morallo master.
# Overlay every file in installer/payload/ over whatever the binary step laid down,
# backing up the upstream one as *.xwau-orig (once). Each file is sha256-pinned via
# installer/payload/SHA256SUMS.txt so a bad bundled file fails loudly. See
# installer/payload/README.md; drop a file here once upstream ships its fix.
# xwau_install_payload_overlays GAME SCRIPT_DIR
xwau_install_payload_overlays() {
    local game="$1" script_dir="$2"
    local pay="$script_dir/installer/payload" sums="$script_dir/installer/payload/SHA256SUMS.txt"
    [ -f "$sums" ] || die "payload manifest missing: $sums"
    ( cd "$pay" && sha256sum -c SHA256SUMS.txt ) >/dev/null \
        || die "bundled payload checksum mismatch (see $sums)"
    log "Overlaying bundled fixes over upstream binaries"
    local f tgt
    while read -r _sha f; do
        [ -n "$f" ] || continue
        [ -f "$pay/$f" ] || die "payload file listed in SHA256SUMS.txt but missing: $pay/$f"
        tgt="$(find "$game" -maxdepth 1 -iname "$f" | head -1)"; tgt="${tgt:-$game/$f}"
        [ -f "$tgt" ] && [ ! -f "$tgt.xwau-orig" ] && cp "$tgt" "$tgt.xwau-orig"
        cp -f "$pay/$f" "$tgt"
        echo "    installed $f (bundled fix)"
    done < "$sums"
}

# ---- win64 binary overlay — OUR built binaries (--our-binaries / --bin-dir fallback) ----
# xwau_install_binaries GAME BIN_DIR RELEASE_TAG WORK
# If BIN_DIR is empty, downloads the binaries from the GitHub release RELEASE_TAG
# (checksum-verified) into WORK; BIN_DIR is the developer override for local builds.
XWAU_RELEASE_BASE="https://github.com/psoetens/xwau-linux/releases/download"
XWAU_BIN_FILES="ddraw_effects.dll TGSMUSH.DLL hook_patcher.dll hook_32bpp_net.dll hook_concourse_net.dll hook_32bpp_bridge.dll hook_concourse_bridge.dll Alliance.exe Alliance.jpg Alliance.ico AllianceTools.txt SoundClick.wav SoundLoad.wav SoundPlay.wav XwaJoystickConfig.exe XwaJoystickConfig.ico hook_joystick_ff.cfg"
xwau_install_binaries() {
    local game="$1" bin_dir="$2" release_tag="${3:-}" work="${4:-$HOME/.cache/xwau-linux-install}"
    if [ -n "$bin_dir" ]; then
        [ -d "$bin_dir" ] || die "--bin-dir not found: $bin_dir"
        log "Installing win64 binaries from $bin_dir (local override)"
    else
        [ -n "$release_tag" ] || die "no --bin-dir and no --release tag"
        bin_dir="$work/bin-$release_tag"
        mkdir -p "$bin_dir"
        log "Downloading win64 binaries from release $release_tag"
        ( cd "$bin_dir"
          local f
          for f in $XWAU_BIN_FILES SHA256SUMS.txt; do
              [ -f "$f" ] && continue
              # -f: fail on HTTP errors (else a 404 body like "Not Found" gets saved
              # as the file and poisons this cache dir for every later run). Drop any
              # partial/empty file on failure so nothing bad is left behind.
              curl -fL -o "$f" "$XWAU_RELEASE_BASE/$release_tag/$f" || { rm -f "$f"; exit 1; }
          done
          sha256sum -c SHA256SUMS.txt
        ) || die "win64 binary download/checksum failed (release $release_tag)"
    fi
    _xwau_put() {  # src-basename backup-suffix
        local f="$1" suffix="$2"
        [ -f "$bin_dir/$f" ] || die "missing $f in $bin_dir"
        local tgt; tgt="$(find "$game" -maxdepth 1 -iname "$f" | head -1)"; tgt="${tgt:-$game/$f}"
        [ -f "$tgt" ] && [ ! -f "$tgt$suffix" ] && cp "$tgt" "$tgt$suffix"
        cp "$bin_dir/$f" "$tgt"; echo "    installed $f"
    }
    _xwau_put ddraw_effects.dll      .xwau-orig   # force-shim ddraw (HD concourse on wine-11)
    _xwau_put TGSMUSH.DLL            .xwau-orig   # MF video backend
    _xwau_put hook_patcher.dll       .ijw-orig    # NATIVE reimpl (no CLR-bootstrap deadlock)
    _xwau_put hook_32bpp_net.dll     .ijw-orig    # native CLR-hosting shim
    _xwau_put hook_concourse_net.dll .ijw-orig    # native CLR-hosting shim
    # Native (no-.NET) XWA launcher: replaces the stock WPF Alliance.EXE, which
    # renders black on plain wine. Backs the stock one up as *.xwau-orig; the
    # case-insensitive find in _xwau_put resolves the on-disk Alliance.EXE.
    _xwau_put Alliance.exe           .xwau-orig   # native launcher (win64, no .NET)
    # Native (no-.NET) joystick configurator — launched from the launcher's
    # built-in "Joystick Configurator" button. Replaces the stock .NET one
    # (which renders black on plain wine, like the old launcher).
    _xwau_put XwaJoystickConfig.exe  .xwau-orig   # native joystick config (win64, no .NET)
    local b
    for b in hook_32bpp_bridge.dll hook_concourse_bridge.dll; do
        [ -f "$bin_dir/$b" ] && cp "$bin_dir/$b" "$game/$b" && echo "    installed $b"
    done
    # Launcher/tool support files (background, tool menu, icons, click sounds).
    # Placed next to a case-resolved existing copy when present, else at the name.
    local s tgt
    for s in Alliance.jpg Alliance.ico AllianceTools.txt SoundClick.wav SoundLoad.wav SoundPlay.wav XwaJoystickConfig.ico; do
        [ -f "$bin_dir/$s" ] || continue
        tgt="$(find "$game" -maxdepth 1 -iname "$s" | head -1)"; tgt="${tgt:-$game/$s}"
        cp "$bin_dir/$s" "$tgt" && echo "    installed $s"
    done
    # hook_joystick_ff.cfg: default config for the (XWAU-shipped) hook_joystick_ff.dll.
    # Install ONLY IF ABSENT so a reinstall never clobbers a user's FF settings
    # (the config overlay + remove step preserve user *.cfg).
    if [ -f "$bin_dir/hook_joystick_ff.cfg" ]; then
        if [ -z "$(find "$game" -maxdepth 1 -iname hook_joystick_ff.cfg)" ]; then
            cp "$bin_dir/hook_joystick_ff.cfg" "$game/hook_joystick_ff.cfg" && echo "    installed hook_joystick_ff.cfg (default)"
        else
            echo "    kept existing hook_joystick_ff.cfg"
        fi
    fi
    # hook_keyboard_bg.dll is intentionally NOT installed on win64 (the Esc focus-loss
    # it fixed was the win32 sidecar window; not reproducible here — verified).
}

# ---- config overlay (win64: HD concourse on, side processes on, no VA workarounds) ----
# xwau_config_overlay GAME RESOLUTION PACE
xwau_config_overlay() {
    local game="$1" resolution="$2" pace="$3"
    if [ -z "$pace" ]; then
        local hz; hz=$(command -v xrandr >/dev/null && xrandr --current 2>/dev/null | /usr/bin/grep -oP '[0-9.]+(?=\*)' | head -1 | cut -d. -f1 || echo "")
        if   [ -z "$hz" ];     then pace=1
        elif [ "$hz" -le 70 ]; then pace=1
        elif [ "$hz" -le 150 ];then pace=2
        else                        pace=3; fi
        echo "    detected refresh ~${hz:-?} Hz -> concourse pace $pace"
    fi
    log "Applying Linux config overlay"
    python3 - "$game" "$resolution" "$pace" <<'PYCFG'
import sys, os, re
game, resolution, pace = sys.argv[1], sys.argv[2], sys.argv[3]
def find(name):
    for e in os.listdir(game):
        if e.lower() == name.lower():
            return os.path.join(game, e)
    return os.path.join(game, name)
def read(path):
    with open(path, 'rb') as f: raw = f.read()
    eol = '\r\n' if b'\r\n' in raw else '\n'
    return raw.decode('latin-1').split(eol), eol
def write(path, lines, eol):
    with open(path, 'wb') as f: f.write(eol.join(lines).encode('latin-1'))
def set_key(path, key, value, section=None):
    lines, eol = read(path) if os.path.exists(path) else ([], '\r\n')
    sec = None; in_target = section is None
    pat = re.compile(r'^\s*' + re.escape(key) + r'\s*=', re.I); last = len(lines)
    for i, line in enumerate(lines):
        m = re.match(r'^\s*\[(.+)\]\s*$', line)
        if m:
            if in_target and section is not None: last = i
            sec = m.group(1).strip().lower()
            in_target = section is None or sec == section.lower(); continue
        if in_target and pat.match(line):
            lines[i] = f'{key} = {value}'; write(path, lines, eol)
            print(f'  {os.path.basename(path)}{"["+section+"]" if section else ""}: {key} = {value}'); return
        if in_target and section is not None and line.strip(): last = i + 1
    if section is not None and (sec is None or not any(
            re.match(r'^\s*\[' + re.escape(section) + r'\]\s*$', l, re.I) for l in lines)):
        lines += [f'[{section}]']; last = len(lines)
    lines.insert(last, f'{key} = {value}'); write(path, lines, eol)
    print(f'  {os.path.basename(path)}{"["+section+"]" if section else ""}: {key} = {value} (added)')

ddraw = find('ddraw.cfg')
set_key(ddraw, 'HDConcourseEnabled', '1')        # force-shim ddraw renders it on wine-11
set_key(ddraw, 'EnableSideProcess', '1')         # side process: see the note below
set_key(ddraw, 'TgSmushSwapchainPresentEnabled', '1')
set_key(ddraw, 'TextFontFamily', 'DejaVu Sans')
set_key(ddraw, 'Text2DRendererEnabled', '1')
set_key(ddraw, 'Radar2DRendererEnabled', '1')

hooks = find('Hooks.ini')
set_key(hooks, 'HDConcourseTextFont', 'Liberation Mono', section='hook_concourse')
# Load resources from the SIDE PROCESS, matching XWAU's own shipped default
# (Configurator/DefaultConfig/Hooks.ini ships these as 1; b893905 overrode them
# to 0 on the theory that win64/WoW64 had removed the 32-bit memory problem).
# It had not: new-WoW64 moves WINE's allocations above 4 GB, but the 32-bit game
# still loads all its resources inside the low 4 GB. Measured 2026-08-28, same
# soak harness and missions, only this flag differing -- largest CONTIGUOUS free
# run at mission load 2/3/4:  1859/1896/1896 MB with it, vs 796/653/653 without,
# and 250-740 MB less committed throughout. This is the single biggest lever on
# XWA's address-space pressure -- bigger than all our hook/ddraw fixes combined.
set_key(hooks, 'EnableSideProcess', '1', section='hook_concourse')
set_key(hooks, 'EnableSideProcess', '1', section='hook_32bpp')
if resolution:
    w, h = resolution.lower().split('x')
    # hook_resolution ships IsAutoResolutionEnabled=0, which makes it ignore the
    # Width/Height keys entirely (the "half-size menu" fix was a no-op without
    # this). Enabling it makes the hook honour our resolution. NB: it still won't
    # resize the ddraw swapchain (that's desktop-driven) — it fixes the 2D menu
    # layout that reads the hook_resolution size.
    set_key(hooks, 'IsAutoResolutionEnabled', '1', section='hook_resolution')
    set_key(hooks, 'ResolutionWidth', w, section='hook_resolution')
    set_key(hooks, 'ResolutionHeight', h, section='hook_resolution')

# win64 has no 32-bit VA ceiling -> the win32 mitigations are intentionally absent
# (no SSAO raytracing/HDR force-off, no SkinsSizeThreshold, no dxvk fps cap).

vrp = find('VRParams.cfg')
if os.path.exists(vrp):
    set_key(vrp, 'concourse_animations_at_25fps', pace)

tgs = find('TGSmush.cfg')
# The Media-Foundation TgSmush honours only MFSoftwarePresent (+ PreserveAspectRatio);
# it ignores the older ForceBackend / MFD3DPresent keys. MFSoftwarePresent=1 is the
# intended mode (confirmed by JeremyAnsel): the mp4 plays in the MAIN game window
# instead of a separate popup, avoiding the window-switch flicker AND the Linux
# compositor occlusion stall. The old keys are left unset (harmless if stale copies
# linger from a prior install; the DLL disregards them).
set_key(tgs, 'MFSoftwarePresent', '1')
PYCFG
}

# ---- 64-bit codec deps for HD cutscenes --------------------------------------
# Under new-WoW64 the game is a 64-bit process, so GE's 64-bit gstreamer cutscene
# plugins (libgstlibav/isomp4/videoparsersbad -> ffmpeg) load and need a slice of
# the host's 64-bit userland that GE does NOT ship. Two of those deps are "soname
# traps" we stage ourselves (see xwau_stage_leaf); the rest MUST come from the
# host — notably the GPU/display libs (libva/libvdpau/libdrm/libX11...) which have
# to match the running driver and so can't be bundled. These are the host's
# NATIVE 64-bit libs, so on any desktop they are already present (no multilib
# needed — that 32-bit burden is gone with new-WoW64). This by-name list is
# coupled to the pinned GE-Proton version (GE-Proton10-34); if GE_NAME is bumped,
# re-derive it with:
#   LD_LIBRARY_PATH=$GE/lib/x86_64-linux-gnu ldd $GE/lib/x86_64-linux-gnu/gstreamer-1.0/libgstlibav.so
# (glibc base libc/libm/ld-linux are omitted: if any x86-64 lib resolves, they do).
XWAU_CODEC_SONAMES="libglib-2.0.so.0 libgobject-2.0.so.0 libgmodule-2.0.so.0 \
libz.so.1 libffi.so.8 libpcre2-8.so.0 libatomic.so.1 \
libva.so.2 libva-drm.so.2 libva-x11.so.2 libvdpau.so.1 libdrm.so.2 \
libX11.so.6 libX11-xcb.so.1 libxcb.so.1 libxcb-dri3.so.0 \
libXext.so.6 libXfixes.so.3 libXau.so.6 libXdmcp.so.6"

# true if the given file is a 32-bit ELF (EI_CLASS byte at offset 4 == 1).
_xwau_is_elf32() { [ "$(od -An -t u1 -j4 -N1 "$1" 2>/dev/null | tr -d ' ')" = 1 ]; }
# true if the given file is a 64-bit ELF (EI_CLASS byte at offset 4 == 2).
_xwau_is_elf64() { [ "$(od -An -t u1 -j4 -N1 "$1" 2>/dev/null | tr -d ' ')" = 2 ]; }

# true if a 64-bit build of $1 (soname) is in the loader cache. The x86-64 entries
# carry an arch tag of "(libc6,x86-64)" while i386 ones read "(libc6)"; keep only
# the x86-64 variants. Works on Debian and Fedora.
_xwau_have64() {  # $1 = soname   (reads cached $_XWAU_LDC)
    printf '%s\n' "$_XWAU_LDC" | grep -F "$1 (" | grep -F 'x86-64' | grep -q .
}

# Print a copy-pasteable, per-distro "install the 64-bit codec libs" command.
# These are native 64-bit libs (no multilib), so they are almost always already
# present on a desktop — this hint is only for a minimal/headless host missing one.
_xwau_codec_fixhint() {  # $1 = space-separated missing sonames (for context only)
    local id like ctx
    id="$(. /etc/os-release 2>/dev/null; echo "${ID:-}")"
    like="$(. /etc/os-release 2>/dev/null; echo "${ID_LIKE:-}")"
    ctx="$id $like"
    if [ -f /run/ostree-booted ]; then
        cat <<'EOF'
  Your system is image-based (immutable / ostree, e.g. Bazzite/Silverblue).
  These 64-bit libs ship preinstalled there, so hitting this is very unusual.
  Layering is discouraged (needs a reboot), but the direct fix is:
      sudo rpm-ostree install glib2 zlib-ng-compat libffi pcre2 libatomic \
        libva libvdpau libdrm libX11 libxcb libXext libXfixes libXau libXdmcp \
        && systemctl reboot
EOF
        return
    fi
    case "$ctx" in
        *fedora*|*rhel*|*centos*)
            cat <<'EOF'
  Fedora / RHEL — run:
      sudo dnf install -y glib2 zlib-ng-compat libffi pcre2 libatomic bzip2-libs \
        libva libvdpau libdrm libX11 libxcb libXext libXfixes libXau libXdmcp
EOF
            ;;
        *arch*|*manjaro*)
            cat <<'EOF'
  Arch / Manjaro — run:
      sudo pacman -S --needed glib2 zlib libffi pcre2 bzip2 libva libvdpau \
        libdrm libx11 libxcb libxext libxfixes libxau libxdmcp gcc-libs
EOF
            ;;
        *debian*|*ubuntu*|*mint*)
            cat <<'EOF'
  Debian / Ubuntu / Mint — run:
      sudo apt update && sudo apt install -y \
        libglib2.0-0t64 zlib1g libffi8 libpcre2-8-0 libatomic1 libbz2-1.0 \
        libva2 libva-drm2 libva-x11-2 libvdpau1 libdrm2 libx11-6 libx11-xcb1 \
        libxcb1 libxcb-dri3-0 libxext6 libxfixes3 libxau6 libxdmcp6
  (on releases predating the t64 transition, use libglib2.0-0 instead.)
EOF
            ;;
        *)
            cat <<'EOF'
  Unknown distro — install the 64-bit build of each library listed above with
  your package manager, then re-run this installer.
EOF
            ;;
    esac
}

# Fail EARLY (before any download/extraction) if the host lacks the 64-bit stack
# HD cutscenes need. GE-independent: probes XWAU_CODEC_SONAMES via ldconfig, so it
# runs before the GE donor is even fetched. The two soname-trap leaves (libvpx.so.6,
# libbz2.so.1.0) are intentionally NOT probed here — xwau_stage_leaf always provides
# them, so their absence is never a reason to abort.
xwau_codec_preflight() {  # $1 = 1 to bypass the die (--skip-codec-check)
    local skip="${1:-0}"
    log "Checking 64-bit codec deps for HD cutscenes (before download)"
    local _XWAU_LDC
    _XWAU_LDC="$( { ldconfig -p 2>/dev/null || /sbin/ldconfig -p 2>/dev/null; } || true )"
    local missing="" s
    for s in $XWAU_CODEC_SONAMES; do
        _xwau_have64 "$s" || missing="$missing $s"
    done
    missing="${missing# }"
    if [ -z "$missing" ]; then
        echo "    64-bit codec stack present"
        return 0
    fi
    warn "missing 64-bit libraries required for HD cutscenes:"
    printf '      %s\n' $missing
    echo
    _xwau_codec_fixhint "$missing"
    echo
    if [ "$skip" = 1 ]; then
        warn "--skip-codec-check set: continuing anyway; HD cutscenes will be BLACK (audio only)"
        return 0
    fi
    die "install the 64-bit libraries above (single command in the box), then re-run — or pass --skip-codec-check to install without HD cutscenes."
}

# Stage one "soname-trap leaf" into LIBDIR under the exact name GE's plugins ask
# for, in the given ELF arch (elf32|elf64). GE ships neither, and the host either
# lacks it (libvpx: no distro ships .so.6 anymore) or has it under an incompatible
# soname (Fedora patches bzip2 to libbz2.so.1 vs the Debian soname libbz2.so.1.0).
# Order: repo-bundled copy (installer/lib/<name>.<arch>) -> exact host name ->
# compatible host name (ABI-identical; copied+renamed) -> release download. Every
# candidate is ELF-class-verified so a wrong-arch same-named lib is never staged.
# Both leaves are BSD/bzip2-licensed and redistributable. Under new-WoW64 the game
# is a 64-bit process, so the standalone installer stages the elf64 variants.
xwau_stage_leaf() {  # $1=arch(elf32|elf64) $2=libdir $3=wanted-soname $4=release_tag [compat basenames...]
    local arch="$1" libdir="$2" want="$3" tag="$4"; shift 4
    local bits sfx iself sysdirs r steamdirs=""
    if [ "$arch" = elf64 ]; then
        bits=64; sfx=amd64; iself=_xwau_is_elf64
        sysdirs="/usr/lib/x86_64-linux-gnu /usr/lib64 /usr/lib"
    else
        bits=32; sfx=i386; iself=_xwau_is_elf32
        sysdirs="/usr/lib/i386-linux-gnu /usr/lib32 /usr/lib"
    fi
    if [ -f "$libdir/$want" ]; then log "${bits}-bit $want already staged"; return 0; fi
    log "Staging ${bits}-bit $want (HD cutscene codec dep)"
    # 1) copy shipped alongside the installer (offline; no host/release dependency)
    local bundle; bundle="$(dirname "${BASH_SOURCE[0]}")/lib/$want.$sfx"
    if [ -f "$bundle" ] && "$iself" "$bundle"; then
        mkdir -p "$libdir"; cp -fL "$bundle" "$libdir/$want"
        echo "    staged from bundled $bundle"; return 0
    fi
    # 2) exact or ABI-compatible host copy (incl. any Steam runtime, flatpak/snap too)
    while IFS= read -r r; do
        [ -n "$r" ] || continue
        if [ "$arch" = elf64 ]; then
            steamdirs="$steamdirs $r/steamapps/common/SteamLinuxRuntime_sniper/*/files/lib/x86_64-linux-gnu"
        else
            steamdirs="$steamdirs $r/ubuntu12_32 $r/steamrt32 $r/steamapps/common/SteamLinuxRuntime_sniper/*/files/lib/i386-linux-gnu"
        fi
    done < <(xwau_steam_roots)
    local names="$want $*" d n src=""
    for d in $sysdirs $steamdirs ; do
        [ -d "$d" ] || continue
        for n in $names; do
            if [ -f "$d/$n" ] && "$iself" "$d/$n"; then src="$d/$n"; break 2; fi
        done
    done
    if [ -n "$src" ]; then
        mkdir -p "$libdir"; cp -fL "$src" "$libdir/$want"; echo "    staged from $src"; return 0
    fi
    # 3) release download (last resort): arch-tagged asset, then bare name
    mkdir -p "$libdir"
    if curl -fLsS -o "$libdir/$want" "$XWAU_RELEASE_BASE/$tag/$want.$sfx" \
       || curl -fLsS -o "$libdir/$want" "$XWAU_RELEASE_BASE/$tag/$want"; then
        echo "    downloaded from release $tag"; return 0
    fi
    rm -f "$libdir/$want"
    warn "no ${bits}-bit source for $want found (bundled / host / release $tag) — HD cutscenes may be black; drop $want in $libdir/ or upload it to the release"
    return 1
}

# ---- Steam: create the Proton prefix without a manual game launch ------------
# Steam normally builds compatdata/<appid>/pfx on first game launch. We do the
# same thing standalone (Steam MUST be closed) by invoking the chosen Proton
# through the Steam Linux Runtime (sniper) entry-point with the compat env Steam
# would set, running wineboot. Best-effort: prints a warning and returns non-zero
# on any failure so the caller can fall back to the manual "launch once" steps.

# Locate SteamLinuxRuntime_sniper/_v2-entry-point. It lives in the *main* Steam
# library, which may differ from the game's library — so check the steam root and
# the game's library first, then any path in libraryfolders.vdf. Prints the path.
xwau_find_slr() {  # $1=steam_root  $2=game_steamapps
    local d p lf
    for d in "$1/steamapps/common/SteamLinuxRuntime_sniper/_v2-entry-point" \
             "$2/common/SteamLinuxRuntime_sniper/_v2-entry-point"; do
        [ -x "$d" ] && { echo "$d"; return 0; }
    done
    lf="$1/steamapps/libraryfolders.vdf"
    if [ -f "$lf" ]; then
        while IFS= read -r p; do
            d="$p/steamapps/common/SteamLinuxRuntime_sniper/_v2-entry-point"
            [ -x "$d" ] && { echo "$d"; return 0; }
        done < <(grep -oE '"path"[[:space:]]+"[^"]+"' "$lf" | sed -E 's/.*"([^"]+)"$/\1/')
    fi
    return 1
}

# Create the prefix. $1=proton_dir $2=compatdata_dir $3=steam_root $4=slr_entry
xwau_create_proton_prefix() {
    local proton_dir="$1" compatdata="$2" steam_root="$3" slr="$4"
    local proton="$proton_dir/proton"
    [ -f "$proton" ] || { warn "no 'proton' script in $proton_dir"; return 1; }
    [ -x "$slr" ]    || { warn "Steam Linux Runtime (sniper) entry-point not usable: $slr"; return 1; }
    mkdir -p "$compatdata"
    log "Creating Proton prefix with $(basename "$proton_dir") (no game launch needed)"
    STEAM_COMPAT_DATA_PATH="$compatdata" \
    STEAM_COMPAT_CLIENT_INSTALL_PATH="$steam_root" \
    timeout 300 "$slr" --verb=waitforexitandrun -- \
        "$proton" waitforexitandrun wineboot >/dev/null 2>&1
    local rc=$?
    [ "$rc" = 0 ] || { warn "prefix creation via Proton exited rc=$rc"; return 1; }
    [ -d "$compatdata/pfx/drive_c" ] || { warn "prefix not created (no pfx/drive_c)"; return 1; }
    return 0
}

# ---- remove / reinstall support ---------------------------------------------
# Restore the game dir to the pristine snapshot the installer took at first run.
# This removes ALL our changes that live in the game dir (payload, replaced DLLs,
# the manifest, and the standalone launcher + .linux-lib64) in one shot. The
# .vanilla dir is a SIBLING of the game dir, so it is never touched by the sync.
xwau_remove_gamefiles() {  # $1=game
    local game="$1" van="$1.vanilla"
    [ -d "$van" ] || die "no vanilla backup at $van — nothing to restore (was this installed by us?)"
    # Preserve USER DATA across the vanilla restore: pilots/saves + configs. The
    # XWAU payload zips contain no .cfg/.ini, so nothing regenerates over these;
    # on --reinstall the config overlay re-applies its keys per-key (merge).
    # Hooks.ini is intentionally NOT preserved — it's the install marker (the
    # payload skips if present) and is fully mod/overlay-managed, so it's
    # regenerated. Resolution/preset/ratio/pace come back via the manifest.
    local stash; stash="$(mktemp -d)"; local saved=0 item f base
    for item in UserData "Pilots Backup" pilot.bak; do          # pilots / saves
        [ -e "$game/$item" ] && { cp -a "$game/$item" "$stash/"; saved=1; }
    done
    shopt -s nullglob nocaseglob
    for f in "$game"/*.cfg "$game"/*.ini "$game"/*.plt; do      # user configs + root pilots
        base="$(basename "$f")"
        [ "${base,,}" = "hooks.ini" ] && continue               # marker: regenerate, don't keep
        cp -a "$f" "$stash/"; saved=1
    done
    shopt -u nullglob nocaseglob

    log "Restoring vanilla game files from $(basename "$van")"
    if command -v rsync >/dev/null 2>&1; then
        rsync -a --delete "$van/" "$game/"
    else
        find "$game" -mindepth 1 -delete
        cp -a "$van/." "$game/"
    fi
    if [ "$saved" = 1 ]; then
        cp -a "$stash/." "$game/"                               # user versions win over vanilla defaults
        echo "    preserved your pilots + configs (Hooks.ini regenerated)"
    fi
    rm -rf "$stash"
    echo "    game dir restored to vanilla"
}

# ---- protect pilots from the XWAU root->UserData migration ------------------
# XWAU 2025 moves pilots from the game ROOT into UserData/XWAU/Pilot/ during its
# payload install. If a same-named pilot already lives there, the root copy WINS
# and the UserData one is gone -- and the root copy is usually the stale one: our
# vanilla restore puts the pre-mod root *.plt back (correct for vanilla play),
# while UserData/ holds the pilot the user has actually been flying. Measured on
# a real Steam reinstall 2026-08-30: an active pilot from 2026-08-29 was replaced
# by its June root namesake. So before every payload replay, break the collision:
# keep BOTH files, and make sure the migration cannot overwrite the newer one.
xwau_protect_root_pilots() {  # $1=game
    local game="$1" f base ud n=0
    shopt -s nullglob nocaseglob
    for f in "$game"/*.plt; do
        base="$(basename "$f")"; ud="$game/UserData/XWAU/Pilot/$base"
        [ -f "$ud" ] || continue                 # no collision: migration is a plain move
        cmp -s "$f" "$ud" && continue            # same bytes: migration is a no-op
        if [ "$f" -nt "$ud" ]; then              # root is NEWER -> let it migrate, keep the other
            cp -a "$ud" "$ud.userdata-bak"
            echo "    kept the UserData copy of $base as $base.userdata-bak (root pilot is newer)"
        else                                     # root is STALE -> hide it from the migration
            mv "$f" "$f.root-bak"
            echo "    kept the stale root $base as $base.root-bak (UserData pilot is newer)"
        fi
        n=$((n+1))
    done
    shopt -u nullglob nocaseglob
    [ "$n" = 0 ] || echo "    protected $n pilot(s) from the XWAU root->UserData migration"
    return 0
}

# Record what was installed so --reinstall can replay it without re-passing the
# big XWAU zips. Lives in the game dir (wiped by --remove; --reinstall reads it
# into memory BEFORE removing). Args after $1 are key=value pairs.
xwau_write_manifest() {  # $1=game  key=value...
    local game="$1"; shift
    python3 - "$game/.xwau-install.json" "$@" <<'PY'
import sys, json, os
mf = sys.argv[1]
# Paths the installer cannot re-derive: a resume run (--skip-xwau) passes no
# --xwau-full/--xwau-upd, and writing those empty values over the recorded ones
# left the next --reinstall dead ("XWAU Full zip not found: <unset>"). Carry the
# previous value forward for these keys only -- every other option stays
# last-run-wins, so dropping e.g. --resolution really does clear it.
CARRY = ("xwau_full", "xwau_upd")
old = {}
if os.path.exists(mf):
    try:
        with open(mf) as f:
            old = json.load(f)
    except Exception:
        old = {}
d = {"schema": 1}
for kv in sys.argv[2:]:
    k, _, v = kv.partition('=')
    if not v and k in CARRY:
        v = old.get(k, "")
    d[k] = v
with open(mf, 'w') as f:
    json.dump(d, f, indent=2); f.write('\n')
PY
    echo "    wrote install manifest: $game/.xwau-install.json"
}

# Load the manifest into MF_* shell vars (safely shell-quoted). Returns 1 if none.
xwau_load_manifest() {  # $1=game
    local mf="$1/.xwau-install.json"
    [ -f "$mf" ] || return 1
    eval "$(python3 - "$mf" <<'PY'
import sys, json, shlex
try:
    d = json.load(open(sys.argv[1]))
except Exception:
    sys.exit(1)
for k in ("variant","release_tag","xwau_full","xwau_upd","ratio","preset","resolution","concourse_pace","appid","game_dir"):
    print("MF_%s=%s" % (k.upper(), shlex.quote(str(d.get(k, "")))))
PY
)" || return 1
}

# ---- config.cfg preservation across (re)install --------------------------------
# The XWAU payload rewrites config.cfg on every (re)install (its Prepare/Finalize
# scripts), which resets user settings — pilot pointer (lastpilot), keybinds,
# audio, graphics. We keep a persistent per-game backup of the latest config.cfg
# and restore it AFTER the payload, so the user's settings survive. Interim
# workaround pending an upstream fix that leaves config.cfg alone.
XWAU_STATE="$HOME/.local/share/xwau-linux"
_xwau_cfg_bak() {  # $1=game -> persistent backup path (per game dir)
    printf '%s/config-%s.cfg' "$XWAU_STATE" "$(printf '%s' "$1" | sha1sum | cut -c1-16)"
}
xwau_backup_config() {  # $1=game — snapshot the current config.cfg (keep latest)
    local src="$1/config.cfg" bak
    [ -f "$src" ] || return 0
    bak="$(_xwau_cfg_bak "$1")"; mkdir -p "$XWAU_STATE"
    cp -a "$src" "$bak" 2>/dev/null && echo "    backed up config.cfg (kept across reinstalls)"
}
xwau_restore_config() {  # $1=game — restore config.cfg over whatever the payload wrote
    local bak; bak="$(_xwau_cfg_bak "$1")"
    [ -f "$bak" ] || return 0
    cp -f "$bak" "$1/config.cfg" 2>/dev/null && echo "    restored your config.cfg (over the payload's)"
}
