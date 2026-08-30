#!/bin/bash
# Steam launch-options wrapper for X-Wing Alliance + XWAU 2025.
#
# Used as a launch-options PREFIX: `... "<game>/xwa-steam-run.sh" %command%`.
# A launch-options prefix runs on the HOST (outside the Proton / pressure-vessel
# container, same as gamescope/mangohud), so it can touch host GNOME settings.
#
# On the first launch the game window is briefly unresponsive while DXVK compiles
# its shader cache, and GNOME then pops the "not responding — Wait / Force Quit"
# dialog. Silence that dialog for the duration of the game only, then restore the
# previous value. No-op off GNOME or without gsettings.
set -u
_CA_RESTORE=""
if command -v gsettings >/dev/null 2>&1 &&
   gsettings get org.gnome.mutter check-alive-timeout >/dev/null 2>&1; then
    _CA_OLD="$(gsettings get org.gnome.mutter check-alive-timeout 2>/dev/null)"
    if gsettings set org.gnome.mutter check-alive-timeout 0 2>/dev/null; then
        _CA_RESTORE="$_CA_OLD"
    fi
fi
_restore() { [ -n "$_CA_RESTORE" ] && gsettings set org.gnome.mutter check-alive-timeout "$_CA_RESTORE" 2>/dev/null || true; }
trap _restore EXIT INT TERM

# ---- bound wine logging -------------------------------------------------
# PROTON_LOG=1 in the launch options makes Proton enable +seh, and when the game
# faults wine emits a full DWARF unwind dump per frame (trace:unwind:*, register
# dumps, CFA instructions). Observed 2026-08-28: an 18 GB steam-361670.log in one
# session, 6 GB from filling the disk, with the I/O storm making the game look
# frozen at the mission briefing. The crash is real, but the firehose hides it.
#
# Keep the lines that diagnose OUR code -- [CONCOURSE]/[CUBE]/[DBG] via debugstr
# and wine's own err: lines -- and drop the unwind tracing. SOAK_WINE_TRACE=1
# restores the unbounded Proton default when you actually want it.
# PROTON_LOG=1 is what makes Proton create ~/steam-<appid>.log at all, so KEEP
# it -- unsetting it silences the channel entirely rather than bounding it.
# Proton only supplies its own noisy default (which includes +seh) when WINEDEBUG
# is unset, so setting WINEDEBUG here wins and drops the unwind tracing while
# keeping the lines that diagnose our code.
if [ "${SOAK_WINE_TRACE:-0}" != "1" ]; then
    export PROTON_LOG=1
    export WINEDEBUG="${WINEDEBUG:--all,+debugstr,err+all}"
fi

# ---- media trace ---------------------------------------------------------
# For diagnosing the AAC failure under PROTON_USE_WOW64. Captures BOTH ends of
# the conversion so we can see where codec_data is lost:
#   qtdemux (GStreamer, mp4 demuxer)  -> does it emit codec_data at all?
#   wine mfplat                       -> is MF_MT_USER_DATA on the media type?
#   aacparse                          -> what caps does it finally receive?
# Deliberately NOT +seh/+unwind: a faulting run with those on wrote an 18 GB log.
# Arm with <gamedir>/soak/mftrace.
for _a in "$@"; do
    case "$_a" in
        *[Aa][Ll][Ll][Ii][Aa][Nn][Cc][Ee].[Ee][Xx][Ee])
            if [ -f "$(dirname "$_a")/soak/mftrace" ]; then
                export PROTON_LOG=1
                export WINEDEBUG="-all,+debugstr,err+all,+mfplat,+mfreadwrite,+quartz"
                export GST_DEBUG="2,qtdemux:5,aacparse:6,decodebin:4"
                echo "[xwa-steam-run] MEDIA TRACE armed" >&2
            fi ;;
    esac
done

# ---- new-WoW64 opt-out ---------------------------------------------------
# PROTON_USE_WOW64=1 in the launch options runs the 32-bit game inside a 64-BIT
# process. The standalone installer handles that by shipping a 64-bit codec
# stack (see 5829ec1), but on Steam we set the flag and left the container's
# media plugins to cope -- and they do not: gstreamer's aacparse fails, the game
# gets no audio at all (A3dCreate failed), and the intro movie aborts glibc
# (munmap_chunk: invalid pointer) when its audio pipeline tears down.
#
# Steam worked for a long time before this flag was added, so default to NOT
# using it. SOAK_USE_WOW64=1 puts it back for A/B testing.
# Measured 2026-08-28: new-WoW64 is worth ~2.35 GB of the game's 4 GB (wine's own
# 32-bit machinery reserves ~2400 MB inside it in OLD-WoW64, vs 56 MB in new).
# So this mode is highly desirable -- it is off only because Proton's container
# did not supply a working 64-bit codec stack for it. Re-enable for codec testing
# with SOAK_USE_WOW64=1 or a <gamedir>/soak/use-wow64 marker file.
_wow64=0
[ "${SOAK_USE_WOW64:-0}" = "1" ] && _wow64=1
for _a in "$@"; do
    case "$_a" in
        *[Aa][Ll][Ll][Ii][Aa][Nn][Cc][Ee].[Ee][Xx][Ee])
            [ -f "$(dirname "$_a")/soak/use-wow64" ] && _wow64=1 ;;
    esac
done
if [ "$_wow64" = "1" ]; then
    export PROTON_USE_WOW64=1
    echo "[xwa-steam-run] PROTON_USE_WOW64=1 (codec test)" >&2
else
    unset PROTON_USE_WOW64
fi

# ---- optional: bypass the XWAU launcher ---------------------------------
# Steam runs %INSTALLDIR%\ALLIANCE.exe (per installScript.vdf). That launcher
# spawns the Xwa*Player side processes and then exits, orphaning them -- they
# appear regardless of EnableSideProcess, which governs the HOOKS, not the
# launcher. Captured 2026-08-28: the launcher's own command is exactly
#   XWingAlliance.exe skipintro   (cwd = game dir, no special env)
# so issuing that directly loses nothing except the extra processes.
#
# Opt in with SOAK_NO_LAUNCHER=1 or by creating <gamedir>/soak/no-launcher.
_bypass=0
[ "${SOAK_NO_LAUNCHER:-0}" = "1" ] && _bypass=1
for _a in "$@"; do
    case "$_a" in
        *[Aa][Ll][Ll][Ii][Aa][Nn][Cc][Ee].[Ee][Xx][Ee])
            case "$(basename "$_a")" in
                [Xx][Ww][Ii][Nn][Gg]*) : ;;   # already the game exe
                *) _dir=$(dirname "$_a")
                   [ -f "$_dir/soak/no-launcher" ] && _bypass=1 ;;
            esac ;;
    esac
done

if [ "$_bypass" = "1" ]; then
    _args=(); _swapped=0
    for _a in "$@"; do
        case "$(basename "$_a")" in
            [Aa][Ll][Ll][Ii][Aa][Nn][Cc][Ee].[Ee][Xx][Ee])
                # skipintro by default; <gamedir>/soak/with-intro keeps the movies
                if [ -f "$(dirname "$_a")/soak/with-intro" ]; then
                    _args+=("$(dirname "$_a")/XWingAlliance.exe"); _swapped=1
                else
                    _args+=("$(dirname "$_a")/XWingAlliance.exe" "skipintro"); _swapped=1
                fi ;;
            *) _args+=("$_a") ;;
        esac
    done
    if [ "$_swapped" = "1" ]; then
        echo "[xwa-steam-run] bypassing the XWAU launcher: running the game exe directly" >&2
        set -- "${_args[@]}"
    fi
fi

# ---- native backtrace on SIGABRT ----------------------------------------
# The media crash appears only as a glibc heap message + SIGABRT on a GStreamer
# worker thread, which wine cannot dispatch ("Exception frame is not in stack
# limits"), so no stack reaches the log. Preloading abrt_backtrace.so catches
# the abort in-place. Arm with <gamedir>/soak/abrt-bt.
for _a in "$@"; do
    case "$_a" in
        *[Aa][Ll][Ll][Ii][Aa][Nn][Cc][Ee].[Ee][Xx][Ee])
            _d=$(dirname "$_a")
            # LD_PRELOAD is SPACE-separated and the Steam game dir contains
            # spaces ("Star Wars X-Wing Alliance"), so preloading from there
            # silently does nothing. Use the space-free deployed copy, which the
            # flatpak override already exposes to the container read-only.
            _BT="$HOME/.local/share/xwau-linux/abrt_backtrace.so"
            if [ -f "$_d/soak/abrt-bt" ] && [ -f "$_BT" ]; then
                export LD_PRELOAD="$_BT${LD_PRELOAD:+:$LD_PRELOAD}"
                echo "[xwa-steam-run] SIGABRT backtrace preload armed" >&2
            fi ;;
    esac
done

"$@"                 # run the real %command% (enters the Proton container)
rc=$?
_restore; trap - EXIT INT TERM
exit "$rc"
