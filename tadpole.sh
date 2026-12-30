#!/bin/bash
# Tadpole — LeapPad2 emulator. One command to run it.
#
#   ./tadpole.sh                 open the Tadpole front end (nothing runs yet;
#                                use File -> Run System Menu, or the wizard)
#   ./tadpole.sh --boot          open it AND start the system menu straight away
#   ./tadpole.sh --shell         ARM shell inside the guest, no viewer
#   ./tadpole.sh --logo          draw the boot logo (quick "is it alive" test)
#   ./tadpole.sh --app NAME      launch an installed app by name or PackageID
#                                (native titles too — straight in, no home screen)
#   ./tadpole.sh --list           list installed apps
#   ./tadpole.sh --run PROG ...  run any guest binary with the viewer up
#   ./tadpole.sh --no-viewer     skip the SDL window
#   ./tadpole.sh --debug         verbose shim logging
#   ./tadpole.sh --touch-debug   red crosshair where the viewer thinks you tapped
#   TADPOLE_GL=0 ./tadpole.sh    use the stock GPU stack (titles will assert)
#   ./tadpole.sh -r 270 ...      start at a fixed rotation. The window turns
#                                with the guest on its own now — portrait for
#                                the LeapPad UI, landscape for a title — so
#                                this is a starting point, not a setting.
#                                Untick Options -> Graphics -> Turn with the
#                                app to make it stick.
#
# Runs on Glasspole, this project's own ARM JIT, whenever one is built or
# bundled; qemu-arm is the fallback. TADPOLE_QEMU="$(command -v qemu-arm)"
# puts a single run back on qemu.
#
# Viewer controls:  arrows = D-pad, Z/X = A/B, Home = menu, Esc = back,
#                   mouse click/drag = stylus, Ctrl+R = turn, Ctrl+Q = quit.

set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# WHICH ENGINE RUNS THE GUEST. Glasspole if this checkout has one built, the
# bundled or installed qemu-arm otherwise — tad_qemu() owns that order and the
# reasoning behind it. A user who installed qemu-user themselves keeps working
# either way; nothing here needs to know which of the two it got.
PROJ="$HERE"
. "$HERE/tools/lib-deps.sh"
QEMU="$(tad_qemu || true)"
if [ -z "$QEMU" ]; then
    echo "tadpole: no ARM engine — neither glasspole nor qemu-arm." >&2
    echo "  cd glasspole && ./fetch-deps.sh && cmake -S . -B build -GNinja && ninja -C build" >&2
    echo "  ./tools/fetch-deps.sh   stages a qemu-arm into build/deps instead" >&2
    echo "  or install your distribution's qemu-user package" >&2
    exit 1
fi
# TELL THE REST OF TADPOLE WHAT IT IS ACTUALLY RUNNING ON.
#
# The viewer needs this for two things it cannot work out for itself: the
# straggler sweep, which only kills processes whose comm matches the engine
# that was launched, and the About box, which used to name qemu unconditionally
# and would now be wrong for most people. It was already read from here when
# the user set it by hand; setting it ourselves means the answer no longer
# depends on whether they did.
export TADPOLE_QEMU="$QEMU"
# DISCOVER the rootfs rather than hardcoding one firmware version. Whatever
# install-firmware.sh extracted lands under rootfs/<version>/…/ubi_rfs, and the
# version is whatever the user's own device shipped with.
ROOTFS=""
for cand in "$HERE"/rootfs/*/ubi_rfs "$HERE"/rootfs/*/*/ubi_rfs; do
    [ -d "$cand" ] || continue
    ROOTFS="$cand"; break
done
: "${ROOTFS:=$HERE/rootfs/MISSING/ubi_rfs}"
# WHICH GUEST FILESYSTEM TO RUN. Normally this checkout's own, but an override
# lets a freshly built viewer drive a DIFFERENT install's content — the games
# and profile in ~/.local/share/tadpole, say — without copying either into the
# other. That is exactly what an A/B capture needs: one variable changed, and
# the thing being measured is the code, not the content.
SYSROOT="${TADPOLE_SYSROOT:-$HERE/runtime/sysroot}"
# Two shim variants, because targets link different libraries: AppManager and
# VideoDaemon pull in libdl.so.0, while the display tools (imager-fb etc.) link
# libz.so.1 and no libdl at all. Both dirs are on the path; whichever the
# binary actually loads provides the interception.
# TADPOLE_GL puts our EGL/GLES1 shims ahead of the stock ones.
#
# ON BY DEFAULT since the software rasteriser became usable: without it every
# native Brio title dies at startup, because the stock libEGL asserts when it
# cannot open /dev/vmem and /dev/ogl_vr5:
#     ERROR src/egl/vr5_platform_fbdev.cpp line 391
#     The memory device has not been opened. <ASSERT>: eglInitialize() failed
# Set TADPOLE_GL=0 to go back to the stock stack.
#
# The viewer's Options -> Graphics checkbox has to work no matter how the
# emulator was started, so when the variable is not already set we read the
# front end's config. Otherwise `./tadpole.sh` silently ignored the checkbox and
# the title asserted, while `TADPOLE_GL=1 ./tadpole.sh` worked — which is
# exactly the confusing pair of behaviours that got reported.
UICFG="${XDG_CONFIG_HOME:-$HOME/.config}/tadpole/ui.cfg"
if [ -z "${TADPOLE_GL:-}" ] && [ -r "$UICFG" ]; then
    TADPOLE_GL="$(awk '$1=="gl"{print $2}' "$UICFG" | tail -1)"
fi
: "${TADPOLE_GL:=1}"
export TADPOLE_GL

# THE FRAME CAP, READ THE SAME WAY AND FOR EXACTLY THE SAME REASON.
#
# Reported against a Didj title: "the fps limit stopped working, it is stuck at
# 60 no matter what, and restarting does not help". Sixty is not a coincidence —
# it is the hardcoded fallback in BOTH pacers, tadpole_shim.c's VSYNC_HZ_DEFAULT
# and pace_frame() in tadpole_gles_core.c — so an unset TADPOLE_HZ pins the guest
# there and no amount of clicking the row in Graphics can move it. The viewer's
# own spawn path has always exported this (guest_setenv, tadpole_view.c); a
# guest launched by THIS script never got it, so which of the two started the
# title decided whether the setting existed. Same trap as TADPOLE_GL above.
#
# NOT `: "${TADPOLE_HZ:=60}"`, and the value is exported only when the file
# actually carries one. Zero is a REAL setting here — the shim reads the
# variable's PRESENCE as "the user has an opinion" and 0 as "uncapped" — so
# defaulting would quietly outlaw uncapped, and exporting an empty string for a
# file that never mentioned a frame cap would override the guest's own default
# with nothing at all.
if [ -z "${TADPOLE_HZ:-}" ] && [ -r "$UICFG" ]; then
    hz="$(awk '$1=="frame_cap"{print $2}' "$UICFG" | tail -1)"
    [ -n "$hz" ] && export TADPOLE_HZ="$hz"
fi

# WHICH LOGO. rcS picks by platform_family — Lucy-Boot-logo.png on a LeapsterGS,
# Valencia-Boot-logoCW.png on everything else, this device included.
#
# "CW" READS AS SIDEWAYS AND IS CORRECT. The panel is portrait, so everything
# the device draws is stored a quarter turn from how it is held — the home
# screen and every title as much as this logo, which is why shots/01-boot-logo.png
# has always looked like that. Presentation is the viewer's `-r` and nothing
# else's, so this is drawn exactly as stored, same as the guest's own output.
BOOTLOGO=/var/screens/Valencia-Boot-logoCW.png

# HLE — HOST-GPU REPLAY — ON BY DEFAULT, read from the same config file.
#
# This used to be opt-in, and the only thing that set it was tools/probe-race.sh.
# A normal launch therefore started the viewer, announced HLE, and then quietly
# software-rasterised instead. The two are not close: the software path draws
# simple screens correctly, visibly mangles busy ones, and is far slower — so
# every "how does this title look" judgement made from a plain launch was
# judging the fallback. Same trap as TADPOLE_GL above, same fix.
#
# AND NOW IT IS THE ONLY PATH. The software rasteriser is deprecated: it is
# years behind the GL core it shares, several times slower, and it cannot
# express state the titles rely on — it samples one texture unit and ignores the
# blend factors. Two real bugs this month were invisible in software for exactly
# that reason. So the config checkbox no longer turns it off (the front end
# shows it ticked and greyed), and a guest that asks for replay and cannot get
# it now STOPS rather than quietly rendering the rest of the session wrongly.
#
# TADPOLE_GL_SOFTWARE=1 is the way back, and it has to be asked for by name:
#
#     TADPOLE_GL_SOFTWARE=1 ./tadpole.sh --app X
#
# It is still the right tool for one job — telling whether a rendering fault is
# in the shared GL core or only in the replay — which is why it is kept at all.
if [ -n "${TADPOLE_GL_SOFTWARE:-}" ] && [ "${TADPOLE_GL_SOFTWARE}" != 0 ]; then
    export TADPOLE_GL_SOFTWARE
    unset TADPOLE_GL_HLE
else
    unset TADPOLE_GL_SOFTWARE
    TADPOLE_GL_HLE=1; export TADPOLE_GL_HLE
fi

LIBS="$HERE/runtime/shimlibs-z:$HERE/runtime/shimlibs:$HERE/runtime/libs"
[ "$TADPOLE_GL" != 0 ] && LIBS="$HERE/runtime/shimlibs-gl:$LIBS"
VIEWER="$HERE/tadpole/viewer/tadpole-view"
export TADPOLE_DIR="${TADPOLE_DIR:-/tmp/tadpole}"

# The command line as typed, kept before the parser shifts it away, so an error
# message can hand back something that can actually be pasted.
ORIG_ARGS=("$@")
use_viewer=1; debug=0; mode=front; scale=2; rotate=""; prog=""; appname=""; declare -a progargs=()
while [ $# -gt 0 ]; do
    case "$1" in
        --boot)      mode=ui ;;          # start the system menu immediately
        --shell)     mode=shell; use_viewer=0 ;;
        --logo)      mode=logo ;;
        --run)       mode=run; shift; prog="${1:-}" ;;
        --app)       mode=app; shift; appname="${1:-}" ;;
        --list)      mode=list; use_viewer=0 ;;
        # What environment would the guest actually be handed? Print it and
        # stop. Two settings have now been reported as "does nothing" because
        # the answer was "not the one you saved" and there was no way to look.
        --print-env) mode=printenv; use_viewer=0 ;;
        --no-viewer) use_viewer=0 ;;
        --debug)     debug=1 ;;
        # Draw a red crosshair at the framebuffer point the viewer computed
        # from your click, and log the mapping. The cross is drawn INTO the
        # guest's pixel buffer, so it is rotated and scaled by exactly the same
        # path as the content: if it appears under your pointer the
        # window->framebuffer mapping is correct and any offset you see is
        # further down the stack; if it does not, the error is right there to
        # measure.
        --touch-debug) export TADPOLE_TOUCH_DEBUG=1 ;;
        -s)          shift; scale="${1:-2}" ;;
        -r)          shift; rotate="${1:-0}" ;;   # 270 = the portrait UI
        --)          shift; progargs=("$@"); break ;;
        *)           progargs+=("$1") ;;
    esac
    shift || true
done

# BEFORE the --no-viewer refusal below and before any mode-specific setup: this
# prints what has been resolved from your shell and from ui.cfg, which is the
# exact layer both "my setting does nothing" reports lived in, and it must work
# on a checkout that cannot boot anything at all.
if [ "$mode" = printenv ]; then
    env | grep '^TADPOLE_' | sort
    exit 0
fi

# NO VIEWER MEANS NO HOST GPU, AND THEREFORE NO RENDERING WORTH TRUSTING.
#
# The replayer lives in the viewer, so `--no-viewer` cannot do host-GPU replay
# by construction. It used to fall back to the software rasteriser silently,
# which is how every compat verdict in this repository came to be recorded on a
# path that cannot multitexture and ignores the blend factors — the reason two
# rendering bugs this month were invisible to the sweep that was supposed to
# find them.
#
# So say it here, once, in the launcher, rather than letting the guest abort a
# few seconds later with less context. Modes that never render are exempt:
# --list and --shell draw nothing.
#
# ALSO EXEMPT: TADPOLE_SUPERVISED. tadpole-view sets it when IT is the one
# invoking us — "Run System Menu" and friends run us with --no-viewer because
# the window we would otherwise open is the one already on screen, not
# because nobody is watching. Real host-GPU replay happens there, same as it
# would through our own viewer. Without this, the front end's own boot path
# hit the same refusal meant for genuinely headless callers and could not
# start the guest at all.
if [ "$use_viewer" = 0 ] && [ "$mode" != list ] && [ "$mode" != shell ] \
   && [ -z "${TADPOLE_SUPERVISED:-}" ] \
   && { [ -z "${TADPOLE_GL_SOFTWARE:-}" ] || [ "${TADPOLE_GL_SOFTWARE}" = 0 ]; }; then
    echo "tadpole: --no-viewer has no host GPU to replay to, and the software" >&2
    echo "  rasteriser is deprecated — it cannot express multitexturing or the" >&2
    echo "  blend factors, so what it draws is not what the device draws." >&2
    echo "" >&2
    echo "  To render for real, drop --no-viewer." >&2
    echo "  To use the software rasteriser deliberately, ask for it:" >&2
    echo "      TADPOLE_GL_SOFTWARE=1 $0 ${ORIG_ARGS[*]}" >&2
    exit 1
fi

# THE FRONT END MUST START WITHOUT SYSTEM FILES. That is the whole point of the
# setup wizard: a first-time user has no firmware yet, and dying here with a
# missing-path error is exactly the wall of text the wizard replaces. Only the
# modes that actually BOOT something need the guest filesystem.
if [ "$mode" != front ]; then
    for f in "$ROOTFS" "$SYSROOT"; do
        [ -e "$f" ] || { echo "missing: $f" >&2
                         echo "No system files installed. Start Tadpole with" >&2
                         echo "  ./tadpole.sh" >&2
                         echo "and follow the setup wizard, or run" >&2
                         echo "  ./tools/install-firmware.sh <LFC_Downloads>" >&2
                         exit 1; }
    done
fi
# The shim is only needed to run a guest; the front end alone does not use it.
if [ "$mode" != front ] && [ ! -e "$HERE/runtime/shimlibs/libdl.so.0" ]; then
    echo "shim not built — run: cd tadpole && make" >&2; exit 1
fi
if [ ! -x "$VIEWER" ]; then
    echo "Tadpole is not built yet. Run:" >&2
    echo "  cd tadpole && make" >&2
    exit 1
fi

# /tmp is a tmpfs on the real device ("/dev/ram0 /tmp tmpfs" in /proc/mounts),
# so it starts EMPTY every boot. Ours is a real directory that persists, which
# means flags from a previous session survive — including /tmp/shutdown and
# /tmp/restart, which make AppManager exit immediately instead of booting.
# Wipe it and re-create only the boot-time contents.
if [ -d "$SYSROOT/tmp" ]; then
    rm -rf "$SYSROOT/tmp"/* 2>/dev/null || true
    printf '1\n'                        > "$SYSROOT/tmp/bulk_ready"
    printf '0'                          > "$SYSROOT/tmp/splash"
    : >                                   "$SYSROOT/tmp/initial"
    # Cartridge state. This file is written by /sbin/cnotify (format "%d, %s")
    # and read by Brio's CartridgeTask, which otherwise learns about carts over
    # /tmp/cart_events_socket from mdev. We have no mdev, so we set it here.
    #
    # The enum is POSITIONAL, in the order the strings appear in cnotify:
    #   0 NONE  1 INSERTED  2 DRIVER_READY  3 READY  4 REMOVED
    #   5 FS_CLEAN  6 CLEAN  7 REINSERT  8 RESTART_APPMANAGER  9 REBOOT
    #
    # We used to hardcode 7 (REINSERT) — i.e. we were telling the UI "that
    # cartridge is bad, take it out and put it back in" on every single boot,
    # which is exactly what the home screen's cart tile then displayed.
    # Report READY when /LF/Cart has contents, NONE when it does not — the same
    # two states a real device reaches via cartridge.sh's `cnotify 3` / no cart.
    if [ -n "$(ls -A "$SYSROOT/LF/Cart" 2>/dev/null)" ]; then
        printf '3, CARTRIDGE_STATE_READY' > "$SYSROOT/tmp/cart_brio_state"
    else
        printf '0, CARTRIDGE_STATE_NONE'  > "$SYSROOT/tmp/cart_brio_state"
    fi
fi
# A stale audio.fmt from a previous run would make the viewer open its device
# with the wrong rate before the guest has negotiated anything.
rm -f "$TADPOLE_DIR/audio.fmt"

# START FROM AN EMPTY RUNTIME DIRECTORY.
#
# Everything in here is regenerated on demand — the framebuffer arena, the
# shared state, the input FIFOs, the GL ring — and stale copies cause two
# reliable bugs: the window opens showing the last frame of the PREVIOUS
# session (a dead frame that looks like a live one), and leftover guests from an
# earlier run leave the arena in a state the new viewer cannot make sense of,
# which shows up as a permanently black screen.
#
# ONLY WHEN THIS INVOCATION OWNS THE VIEWER. Removing the arena while a viewer
# has it mapped is catastrophic: the guest's shim recreates the file, gets a NEW
# inode, and the running viewer goes on reading the old unlinked one — black
# forever, home screen included. That is exactly what happened once already,
# because "Run System Menu" spawns a SECOND tadpole.sh (--no-viewer --boot)
# underneath the first one's viewer, and the child ran this line. The guard is
# `use_viewer`: the child skips it, the parent clears up before any viewer
# exists to map anything.
if [ "$use_viewer" = 1 ]; then
    # Reap guests still bound to this directory first. tadpole.sh execs qemu as
    # a GRANDCHILD, so closing a previous session leaves AppManager and
    # VideoDaemon alive holding the arena; clearing the directory underneath
    # them is what turns a stale run into a black screen.
    #
    # EXCLUDE OUR OWN ANCESTORS, not just $$. The pattern appears in the
    # command line of whatever launched us too, and killing a parent kills the
    # pipeline — a run that dies with no output for no visible reason. Never
    # `pkill -f "$TADPOLE_DIR"` for the same reason.
    _is_ancestor() {
        local p=$$
        while [ "${p:-0}" -gt 1 ]; do
            [ "$p" = "$1" ] && return 0
            p=$(awk '{print $4}' "/proc/$p/stat" 2>/dev/null) || return 1
        done
        return 1
    }
    for _pid in $(pgrep -f "TADPOLE_DIR=$TADPOLE_DIR" 2>/dev/null); do
        _is_ancestor "$_pid" && continue
        kill -9 "$_pid" 2>/dev/null || true
    done
    rm -rf "$TADPOLE_DIR"
fi

# Stranded atomic temp files confuse the next run's reads.
find "$SYSROOT/LF/Bulk" -name '*.atomic' -delete 2>/dev/null || true

mkdir -p "$TADPOLE_DIR"

# Every instance shares TADPOLE_DIR (framebuffers, state, input FIFOs), so two
# concurrent runs silently corrupt each other's display — you end up looking at
# another title's pixels and drawing wrong conclusions. Refuse to start a
# second guest on the same dir.
# THE LOCK PROTECTS A RUNNING GUEST, NOT THE DIRECTORY.
#
# Front-end mode runs no guest at all: it opens the viewer and waits. Taking the
# lock there meant the viewer's own "Run System Menu" — which spawns
# `tadpole.sh --no-viewer --boot` — hit its own parent's lock and refused with
#     tadpole: another instance (pid NNN) is using /tmp/tadpole
# Two processes, one of them doing nothing, deadlocking over a directory neither
# was using yet.
LOCK="$TADPOLE_DIR/.lock"
if [ "$mode" = front ]; then
    LOCK=""            # nothing to guard
elif [ -e "$LOCK" ] && kill -0 "$(cat "$LOCK" 2>/dev/null)" 2>/dev/null; then
    echo "tadpole: another instance (pid $(cat "$LOCK")) is using $TADPOLE_DIR" >&2
    echo "  stop it first, or run with a separate dir:" >&2
    echo "    TADPOLE_DIR=/tmp/tadpole-2 $0 ..." >&2
    exit 1
fi
if [ -n "$LOCK" ]; then
    echo $$ > "$LOCK"
    # Belt and braces for --boot, which DOES take the lock and also starts the
    # viewer: without this the viewer reads its own launcher's lock and greys
    # out the menu items that require an idle system.
    export TADPOLE_LOCK_PID=$$
    cleanup_lock() { rm -f "$LOCK"; }
    trap cleanup_lock EXIT
fi

# WHERE CRASHES ARE KEPT.
#
# One dated directory per run, outside /tmp, so a crash is still there tomorrow
# and two of them can be compared. The shim writes crash.log into it; the
# viewer drops the tail of the guest log beside it when a guest dies having
# written one. Overridable so a soak run can point every iteration at one place.
#
# XDG_STATE_HOME is the right variable for this: it is for data that should
# persist between restarts but is not something the user edits or would miss.
# The no-auto-power-off flag, for sysroots built before it existed.
# setup-sysroot.sh writes this, but an existing install never re-runs it, and
# an update that only helps people who reinstall is not much of an update.
[ -d "$SYSROOT/flags" ] && [ ! -e "$SYSROOT/flags/poweron" ] && \
    : > "$SYSROOT/flags/poweron" 2>/dev/null

# NO TSLIB, SAID THE FIRMWARE'S OWN WAY.
#
# guest() below makes tslib's setup fail so Brio uses its own touch path. But
# Brio only finds that out after loading libts.so, and it then unloads it from
# the button thread while the main thread is loading libAudio.so. This uClibc
# keeps a pointer into what was unloaded, and the next symbol lookup faults at
# ld-uClibc.so.0+0x1a4c before any title is up. It depends on timing, so it
# came and went: 2 of 8 boots without this flag, 0 of 8 with it. With it, Brio
# never loads libts.so at all.
if [ -d "$SYSROOT/flags" ]; then
    if [ -n "${TADPOLE_TSLIB:-}" ]; then rm -f "$SYSROOT/flags/notslib"
    else : > "$SYSROOT/flags/notslib" 2>/dev/null; fi
fi

CRASHDIR="${TADPOLE_CRASHDIR:-${XDG_STATE_HOME:-$HOME/.local/state}/tadpole/crashes/$(date +%Y%m%d-%H%M%S)}"
mkdir -p "$CRASHDIR" 2>/dev/null || CRASHDIR="$TADPOLE_DIR"
export TADPOLE_CRASHDIR="$CRASHDIR"

guest() {
    local bin="$1"; shift
    case "$bin" in /*) [ -e "$bin" ] || bin="$ROOTFS$bin" ;; esac
    ( cd "$SYSROOT"
      # -s 64MB: qemu-user's default 8MB main stack is not enough. Brio and
      # Flash Lite recurse deeply through their scene graph and printf-family
      # calls have large frames; with the default you get a SIGSEGV faulting
      # on "str r1, [sp]" with sp exactly 8MB below the stack base.
      # TSLIB IS DISABLED BY DEFAULT.
      # tslib's module chain (input->pthres->variance->dejitter->linear) has a
      # null ops->read once a touch event actually arrives here, so the first
      # tap crashes with "blx r3" through a null pointer. Brio has its own
      # touchscreen path and says so — "Falling back on touchscreen interface"
      # — and that path handles taps correctly. Point TSLIB_CONFFILE at a
      # nonexistent file so tslib init fails cleanly and Brio uses its own.
      # Set TADPOLE_TSLIB=1 to re-enable tslib (expect the tap crash).
      # TADPOLE_STRACE=1 prints every GUEST SYSCALL. Needed because the shim
      # only sees open/fopen — stat, access and opendir bypass it, so "the
      # guest never opened X" is NOT a conclusion the shim log can support.
      # NO CORE DUMPS BY DEFAULT.
      #
      # A crashing guest drops a qemu core into its cwd, which is the sysroot.
      # 87 of them had accumulated here — 7.6 GB — and none had ever been
      # opened, because the shim writes its own symbolised report and gdb
      # cannot read these anyway: every r-x segment comes out with
      # p_filesz == 0 and there is no NT_FILE note to map them back (see
      # tadpole_crash.c). Running many instances at once would multiply that
      # by the worker count.
      #
      # TADPOLE_CORES=1 restores them for anyone who does want to try.
      [ -n "${TADPOLE_CORES:-}" ] || ulimit -c 0 2>/dev/null || true
      exec "$QEMU" -s 67108864 -L "$SYSROOT" ${TADPOLE_STRACE:+-strace} \
           ${TADPOLE_TSLIB:+-E TSLIB_REAL=1} \
           ${TADPOLE_TSLIB:--E TSLIB_CONFFILE=/nonexistent-ts.conf} \
           -E LD_LIBRARY_PATH="$LIBS" \
           -E TADPOLE_DIR="$TADPOLE_DIR" \
           -E TADPOLE_SYSROOT="$SYSROOT" \
           $([ "$debug" = 1 ] && echo "-E TADPOLE_DEBUG=1") \
           ${TADPOLE_LOG:+-E TADPOLE_LOG="$TADPOLE_LOG"} \
           -E TADPOLE_CRASHDIR="$CRASHDIR" \
           "$bin" "$@" )
}

# CLEAN LAUNCHES. A title whose meta.inf says CleanLaunch=1 (LeapSchool Reading)
# is not loaded by the AppManager that was asked for it. That one writes the
# command to /tmp/bam-wrapper, exits 42, and leaves the device's /usr/bin/app
# loop to run it in a fresh process. Nothing here did, so the title was a black
# screen that "exited" every time.
#
#   run_appmanager HOME [APP PLAYER]    HOME=1 goes back to the home screen
#                                       after the title, as the device does
run_appmanager() {
    local home="$1" rc bapp bplayer bamw="$SYSROOT/tmp/bam-wrapper"
    shift
    while :; do
        rc=0; guest /LF/Base/bin/AppManager "$@" || rc=$?
        [ "$rc" = 42 ] && [ -s "$bamw" ] || return "$rc"
        read -r _ bapp bplayer _ < "$bamw" || true
        case "$bapp" in /LF/*) ;; *) return "$rc" ;; esac
        if [ -e "$SYSROOT/tmp/play_trans_clean" ]; then
            rm -f "$SYSROOT/tmp/play_trans_clean"
            : > "$SYSROOT/tmp/clean_ready"
        fi
        echo "=== clean launch — $bapp ==="
        rc=0; guest /LF/Base/bin/AppManager "$bapp" "${bplayer:-0}" || rc=$?
        # AFTER the run, never before: the new AppManager looks for this file
        # to know it IS the clean launch. Without it, it just asks for another.
        rm -f "$bamw"
        # Only on 42: a closed window kills the guest too, and that must end
        # the script rather than boot the home screen behind it.
        [ "$home" = 1 ] && [ "$rc" = 42 ] || return "$rc"
        set --
    done
}

# THIS USED TO DRAW THE BOOT LOGO HERE, and the only reason nobody minded is
# that it never worked.
#
# The shim creates the framebuffer and state files on first open, and the
# viewer once had to map them before it started — so this ran imager-fb on the
# logo to bring them into being, and the picture was a bonus splash. Two things
# have changed since. The viewer retries try_map() every frame until it
# succeeds (see the note by that call), so nothing needs the arena to exist
# before a guest does; and imager-fb could not resolve __aeabi_uidiv against
# our shim's libz, so for as long as this line has existed it drew nothing,
# created nothing, and was ignored by the `|| true`.
#
# Fixing the shim made it work — which meant the front end sat at rest showing
# LeapFrog branding instead of its own idle screen, and a cold Run System Menu
# flashed a logo at people who have Fast Boot ticked. Neither is something to
# fix twice, so the vestigial step is gone: the first guest creates the arena,
# the viewer maps it when it appears, and the boot logo is drawn by the one
# thing that is supposed to draw it — viewer/tadpole_boot.c, when asked.

viewer_pid=""
if [ "$use_viewer" = 1 ] && [ -x "$VIEWER" ]; then
    # -r ONLY IF ASKED FOR. It used to be passed always, defaulting to 0,
    # which meant starting from this script silently overrode the orientation
    # saved in ui.cfg — and now would also override the window's own idea of
    # which way up the guest is drawing before the guest has said anything.
    "$VIEWER" -s "$scale" ${rotate:+-r "$rotate"} -d "$TADPOLE_DIR" &
    viewer_pid=$!
    trap 'kill $viewer_pid 2>/dev/null' EXIT INT TERM
    sleep 0.5
fi

# THE CONNECT NAG, ANSWERED THE WAY THE DEVICE ANSWERS IT.
#
# "Connect to LeapFrog Connect to get the most out of your LeapPad" goes up on
# the way to the home screen, every boot, and there is nothing behind it here:
# the service it wants closed years ago, and it is one more tap between a user
# and their games. The device's own switch for it lives in Parent Settings ->
# connection nag, and all that switch does is
#
#     _global._uiData._allProfileUIData.ConnectionReminders = <bool>
#
# which lands in the ALL-profiles UIData.json. HomePickerState::CheckForConnectNag
# reads it and, when it is false, returns without pushing ConnectNag.swf —
# measured, headless, by booting with the field set and finding the trace line
# for the check present and the push absent.
#
# So Tadpole writes the same field the device would, at every launch, from the
# front end's setting. Default off; Options -> System Settings turns it back on
# for anyone who wants the device's behaviour exactly.
#
# THE PACKAGE DIRECTORY IS READ, NOT GUESSED: the LPAD UI names itself in
# /LF/Base/LPAD/meta.inf (PackageID="PAD2-0x1F1E0002-100000" on a LeapPad2),
# and that is the directory its UI data sits in. On a device that has never
# booted there is no such file yet, so it is created — and if this ever met a
# system whose id we read wrongly, AppManager would simply make its own and the
# nag would show once more before the next launch caught it.
connect_nag="$(awk '$1=="connect_nag"{print $2}' "$UICFG" 2>/dev/null | tail -1)"
: "${connect_nag:=0}"
[ "$connect_nag" = 0 ] && want_reminders=false || want_reminders=true
set_connect_reminders() {
    local dir f pkg
    dir="$SYSROOT/LF/Bulk/Data/Local/All"
    [ -d "$SYSROOT/LF/Base/LPAD" ] || return 0     # no firmware installed yet
    for f in "$dir"/*/UIData.json; do
        [ -f "$f" ] || continue
        if grep -q '"ConnectionReminders"' "$f"; then
            sed -i "s/\"ConnectionReminders\"[[:space:]]*:[[:space:]]*[a-z]*/\"ConnectionReminders\": $want_reminders/" "$f"
        elif grep -q '^[[:space:]]*{[[:space:]]*}[[:space:]]*$' "$f"; then
            printf '{"ConnectionReminders": %s}\n' "$want_reminders" > "$f"
        else
            sed -i "s/}[[:space:]]*$/,\"ConnectionReminders\": $want_reminders}/" "$f"
        fi
        found=1
    done
    [ -n "${found:-}" ] && return 0
    pkg="$(grep -oE 'PackageID="[^"]*"' "$SYSROOT/LF/Base/LPAD/meta.inf" 2>/dev/null |
           head -1 | cut -d\" -f2)"
    [ -n "$pkg" ] || return 0
    mkdir -p "$dir/$pkg" 2>/dev/null || return 0
    printf '{"ConnectionReminders": %s}\n' "$want_reminders" > "$dir/$pkg/UIData.json"
}
set_connect_reminders

PF="$SYSROOT/LF/Bulk/ProgramFiles"

# Each package's meta.inf names its entry point in AppSo. It is NOT always
# "Main.swf" — Pet Pad uses lowercase "main.swf", and several apps are native
# Brio .so files rather than Flash. Read it rather than guessing.
list_apps() {
    for d in "$PF"/*/; do
        [ -f "$d/meta.inf" ] || continue
        n=$(grep -oE 'Name="[^"]*"'  "$d/meta.inf" | head -1 | cut -d\" -f2)
        a=$(grep -oE 'AppSo="[^"]*"' "$d/meta.inf" | head -1 | cut -d\" -f2)
        case "$a" in
            *.swf) kind="flash" ;;
            *.so)  kind="native (needs AppManager)" ;;
            *)     kind="unknown" ;;
        esac
        printf "  %-28s %-22s %-14s %s\n" "$(basename "$d")" "$n" "$a" "$kind"
    done
}

case "$mode" in
    list)
        printf "  %-28s %-22s %-14s %s\n" PACKAGE NAME ENTRY KIND
        list_apps
        exit 0 ;;
    app)
        found=""
        for d in "$PF"/*/; do
            [ -f "$d/meta.inf" ] || continue
            n=$(grep -oE 'Name="[^"]*"' "$d/meta.inf" | head -1 | cut -d\" -f2)
            b=$(basename "$d")
            case "$b" in *"$appname"*) found="$d"; break ;; esac
            case "$n" in *"$appname"*) found="$d"; break ;; esac
        done
        [ -n "$found" ] || { echo "no app matching '$appname'. try --list" >&2; exit 1; }
        entry=$(grep -oE 'AppSo="[^"]*"' "$found/meta.inf" | head -1 | cut -d\" -f2)
        name=$(grep -oE 'Name="[^"]*"'  "$found/meta.inf" | head -1 | cut -d\" -f2)
        [ -n "$entry" ] || { echo "no AppSo in $found/meta.inf" >&2; exit 1; }
        [ -e "$found/$entry" ] || { echo "entry '$entry' missing in $found" >&2; exit 1; }
        guestpath="/LF/Bulk/ProgramFiles/$(basename "$found")/$entry"
        case "$entry" in
            *.swf)
                echo "=== $name — $guestpath ==="
                guest /LF/Base/Flash/bin/saplayer "$guestpath" ;;
            *)
                # A NATIVE TITLE. It cannot be exec'd — CreateApp has to be
                # called by CAppManager — so hand it to AppManager, which takes
                # the app as argv[1] and the player as argv[2].
                echo "=== $name — $guestpath (direct) ==="
                # SIGN A PLAYER IN, the way the home screen would.
                #
                # CAppManager::Run reads argv[2] as a player ID and calls
                # CSystem::SetCurrentPlayerID with it; with no argument there
                # is no current player, and anything that reads profile data
                # gets nothing back. That is not a hypothetical: GalleryWidget
                # dereferenced the empty result and segfaulted in
                # LTM::Value::asMap(), and it stops doing so the moment a
                # player is set. Launching straight into a title should differ
                # from the home screen in the steps it skips, not in who is
                # playing.
                #
                # The first real profile directory, since a device that has
                # been set up has at least one. TADPOLE_PLAYER overrides.
                pid="${TADPOLE_PLAYER:-}"
                if [ -z "$pid" ]; then
                    for cand in "$SYSROOT"/LF/Bulk/Data/Local/[0-9]*; do
                        [ -d "$cand" ] || continue
                        pid="$(basename "$cand")"; break
                    done
                fi
                : "${pid:=0}"
                echo "    player $pid"
                # AppManager TAKES THE APP AS argv[1] and the player as argv[2].
                # CAppManager::Run only falls back to pushing LPAD/main.swf
                # when it is given nothing to run, so passing a path both
                # launches the title and skips the home screen — no shim hook,
                # no substitution, no reading anyone else's ABI.
                run_appmanager 0 "$guestpath" "$pid" ;;
        esac ;;
    shell)
        # A SHELL THAT ACTUALLY LOOKS AT THE GUEST.
        #
        # This used to be `guest /bin/busybox sh`, which started a real ARM
        # shell and then lied to you about everything it showed. qemu-user
        # does not chroot: its -L prefix redirects open() and stat(), but NOT
        # execve(). So when that shell ran `ls`, it searched the HOST's PATH,
        # found the host's /usr/bin/ls, and qemu handed the exec straight to
        # the host kernel — you got a host directory listing, from a host
        # binary, inside what looked like a guest prompt.
        #
        #     $ ls /          bin boot dev etc home lib64 lost+found opt run
        #     $ cat /etc/hostname
        #     acpc            <- the host's hostname
        #
        # Pointing PATH at the guest instead does not help: exec'ing an ARM
        # binary from a host shell needs binfmt_misc, which needs root, and
        # "cannot execute binary file" is where that ends.
        #
        # So each command is run as its own guest process, where -L works.
        # busybox applets are invoked directly (`busybox ls /`) because that
        # is the one form needing no exec at all. Pipes and redirection belong
        # to the host shell you typed into, not to this.
        echo "Tadpole guest shell — every command runs inside the emulator."
        echo "busybox applets: ls, cat, ps, find, grep, od, mount, ..."
        echo "'exit' to leave."
        while :; do
            printf 'guest %s $ ' "$(basename "$SYSROOT")"
            IFS= read -r line || { echo; break; }
            case "$line" in
                ""|"#"*) continue ;;
                exit|quit) break ;;
            esac
            # shellcheck disable=SC2086
            guest /bin/busybox $line
        done ;;
    logo)
        guest /usr/bin/imager-fb /dev/fb0 "$BOOTLOGO"
        echo "logo drawn to $TADPOLE_DIR/fb0.bin"
        [ -n "$viewer_pid" ] && { echo "viewer showing it; Ctrl+C to stop"; wait $viewer_pid; } ;;
    run)
        guest "$prog" ${progargs[@]+"${progargs[@]}"} ;;
    ui)
        # rcS launches VideoDaemon alongside AppManager; AppManager connects to
        # it over /tmp/video_events_socket.
        #
        # ITS OUTPUT USED TO GO TO /dev/null, and that cost real time: the
        # daemon narrates every step it takes ("Creating Display Surface",
        # "Starting Video", "Stopping Video"), and with all of it discarded the
        # only visible symptom of a failed video was a layer that turned on and
        # went blank again. Prefixed so it does not read as AppManager's.
        # sed -u, not sed: the daemon double-forks and then says very little,
        # so a 4 KB block buffer holds its entire account of a failed video
        # until the process group dies. Unbuffered or not at all.
        guest /LF/Base/bin/VideoDaemon 750 2>&1 | sed -u 's/^/[vd] /' &
        sleep 1
        echo "=== AppManager ==="
        run_appmanager 1 ;;
    front)
        # FRONT END ONLY — nothing boots until the user asks for it.
        #
        # Starting the guest automatically made the emulator feel like a script
        # rather than an application, and it meant a first-time user with no
        # firmware installed got a wall of errors instead of a setup screen. The
        # viewer now owns that decision: File -> Run System Menu, or the wizard
        # it shows when the system files are missing.
        if [ -n "$viewer_pid" ]; then
            wait "$viewer_pid"
        elif [ "$use_viewer" = 0 ]; then
            # --no-viewer WITH NO MODE. The front end is a window and nothing
            # else, so asking for it without one is a contradiction — and
            # answering "viewer not built" sent a script hunting for a missing
            # binary that was sitting right there, built. Say what was actually
            # asked for.
            echo "tadpole: --no-viewer needs something to run." >&2
            echo "  --boot --no-viewer     the system menu, headless" >&2
            echo "  --run PROG --no-viewer a single guest binary" >&2
            exit 2
        else
            echo "viewer not built — run: cd tadpole && make viewer" >&2
            exit 1
        fi ;;
esac
