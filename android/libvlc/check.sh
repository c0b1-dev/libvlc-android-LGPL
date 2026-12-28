#!/bin/bash
#
# check.sh — the rules Android's libVLC package must pass (design D11, task 6.3). The workflow
# runs it on every build; the Android release check (task 8.7) will run it on the package it ships.
#
#   android/libvlc/check.sh <libvlc.aar>
#
# Exits 1 at the first broken rule:
#   1. every ABI in engine.env has the libraries engine.env lists (LIBS: libvlc.so, libvlcjni.so,
#      libc++_shared.so) — and the package nothing else native: no other ABI, no other file (what
#      this script does not know, it cannot check);
#   2. the arm64-v8a libraries are aligned to 16 KB pages (Google Play requires it of 64-bit
#      code for Android 15+);
#   3. libvlc.so is the GPL-free engine, and no library shipped with it carries zvbi, a GPL VLC
#      module or yadif (the same rule as Apple's, Scripts/check-engine-gpl-free.sh); nor does the
#      package carry VLC's Lua scripts (mostly GPL-2+, and only the GPL lua module reads them);
#   4. libvlc.so carries our VLC fix (patches/vlc/9001): it loads ASurfaceTransaction_reparent;
#   5. libvlc.so carries the app's proxy (patches/vlc/9003): it reads the app's Java property
#      (the name EngineProxy.PROPERTY in the core; EngineProxyTest holds the three together), and refuses
#      at the opening what would go past it. ⚠ No text in the library shows that this holds for every
#      spelling of a scheme ("MMSH") and for a radio that breaks off, that https through the proxy does not
#      end the app, nor that an odd http answer does not (patches/vlc/9015 and 9016), nor that a stop comes
#      back from a drive that says nothing (patches/vlc/9017): that takes the app's trial of the built package
#      (run-android.sh in its repository);
#   6. libvlc.so carries the display's close fix (patches/vlc/9004): its time-out message;
#   7. libvlc.so carries the adaptive stop fix (patches/vlc/9005): its debug line;
#   8. libvlc.so carries the decoder's missing-window fix (patches/vlc/9006): its debug line;
#   9. libvlc.so carries the decoder's GPU-readable pictures (patches/vlc/9008): its debug line;
#  10. libvlc.so carries the resume after a seek while paused (patches/vlc/9009): its debug line;
#  11. libvlc.so names a recording's file without the stream's address (patches/vlc/9010): the pattern it names it by;
#  12. libvlc.so carries libsmb2 6.3.2, not 6.1 (VLC patch 9011): one of its new messages;
#  13. libvlc.so knows the one folder on a network drive beside the app's proxy (patches/vlc/9012): it reads the
#      app's second Java property, and has the two lists that keep every other folder out: the letters of an
#      IPv6 address, and the letters and codes no address may hold;
#  14. libvlc.so ends at no smb:// address whose argument has no value (VLC patch 9013): libsmb2's new message;
#  15. libvlc.so opens nothing for an SDP body while a proxy is set (patches/vlc/9014): both modules' refusals;
#  16. libvlc.so speaks no SMB 1 (patches/libvlcjni/0006): neither VLC's dsm module nor libdsm;
#  17. libvlcjni.so stops a player with the player's own lock (patches/libvlcjni/0005): the call it needs for that.
#      (0001 to 0004 are Java. The app's VLCAudioDeviceTest and VLCPlayerLocksTest hold 0003 and 0004);
#  18. every library carries its symbol table (task 8.6): the app's build strips it from what ships
#      and puts it into the bundle, so Play Console names the functions in a native crash; locally,
#      ndk-stack reads it from this package;
#  19. the package carries the licences of the code built into libvlc.so, its contribs (licenses/, with
#      FFmpeg's and GnuTLS's at least; build.sh's collect_licences): the app's licences page shows them.
# Needs `readelf` (binutils on Linux; on a Mac: READELF=<the NDK's llvm-readelf>).
# Held by check-test.sh.

set -euo pipefail
shopt -s nullglob   # no jni folder: the per-ABI loop says what is missing

here=$(cd "$(dirname "$0")" && pwd)
. "$here/engine.env"

fail() { echo "  ⚠ $*"; exit 1; }

[ $# -eq 1 ] || { echo "usage: $0 <libvlc.aar>"; exit 2; }
[ -f "$1" ] || fail "not found: $1"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
unzip -q "$1" -d "$work"

[ ! -e "$work/assets/lua" ] \
  || fail "the package carries VLC's Lua scripts (assets/lua: mostly GPL-2+, read only by the GPL lua module; patches/libvlcjni/0002 leaves them out)."

[ -f "$work/licenses/MISSING" ] && [ -d "$work/licenses/ffmpeg" ] && [ -d "$work/licenses/gnutls" ] \
  || fail "the package carries no licences of the code built into libvlc.so (licenses/ with FFmpeg's and GnuTLS's: build.sh collect_licences)."
echo "  ✓ the licences of $(find "$work/licenses" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ') contribs (licenses/)"

for dir in "$work"/jni/*/; do
  abi=$(basename "$dir")
  case " $ABIS " in *" $abi "*) ;; *) fail "an ABI engine.env does not list: $abi." ;; esac
  for file in "$dir"*; do
    case " $LIBS " in *" $(basename "$file") "*) ;; *) fail "$abi: an unexpected file, $(basename "$file")." ;; esac
  done
done

for abi in $ABIS; do
  dir="$work/jni/$abi"
  for lib in $LIBS; do
    [ -f "$dir/$lib" ] || fail "$abi: $lib missing."
  done
  echo "  ✓ $abi: $LIBS (libvlc.so $(( $(wc -c < "$dir/libvlc.so") / 1048576 )) MB)"

  if [ "$abi" = arm64-v8a ]; then
    for lib in "$dir"/*.so; do
      aligns=$(${READELF:-readelf} -lW "$lib" | awk '$1 == "LOAD" { print $NF }')
      [ -n "$aligns" ] || fail "$abi: no LOAD segments read from $(basename "$lib")."
      for align in $aligns; do
        [ $((align)) -ge 16384 ] || fail "$abi: $(basename "$lib") has a LOAD segment aligned to $align, not 16 KB."
      done
    done
    echo "  ✓ $abi: every library aligned to 16 KB pages"
  fi

  # The engine first: its configure line is read from the first binary.
  shipped=("$dir/libvlc.so")
  for lib in $LIBS; do [ "$lib" = libvlc.so ] || shipped+=("$dir/$lib"); done
  "$here/../../Scripts/check-engine-gpl-free.sh" "${shipped[@]}"

  grep -qaF ASurfaceTransaction_reparent "$dir/libvlc.so" \
    || fail "$abi: libvlc.so lacks our display fix (patches/vlc/9001: no ASurfaceTransaction_reparent)."
  echo "  ✓ $abi: our display fix (patches/vlc/9001)"

  grep -qaF ch.codebits.cobiplayer.proxy "$dir/libvlc.so" \
    || fail "$abi: libvlc.so lacks the app's proxy (patches/vlc/9003: no ch.codebits.cobiplayer.proxy) — the own connection's streams would go direct."
  grep -qaF "refused: it would bypass the app proxy" "$dir/libvlc.so" \
    || fail "$abi: libvlc.so refuses nothing that goes past the app's proxy (patches/vlc/9003: access_New does not ask)."
  echo "  ✓ $abi: the app's proxy, and the refusal beside it (patches/vlc/9003)"

  grep -qaF "still in a surface transaction" "$dir/libvlc.so" \
    || fail "$abi: libvlc.so lacks the display's close fix (patches/vlc/9004) — the player's close can crash."
  echo "  ✓ $abi: the display's close fix (patches/vlc/9004)"

  grep -qaF "ending the downloads in progress" "$dir/libvlc.so" \
    || fail "$abi: libvlc.so lacks the adaptive stop fix (patches/vlc/9005) — an HLS stop can hang."
  echo "  ✓ $abi: the adaptive stop fix (patches/vlc/9005)"

  grep -qaF "no surface: the video context goes before the decoder used it" "$dir/libvlc.so" \
    || fail "$abi: libvlc.so lacks the decoder's missing-window fix (patches/vlc/9006) — closing the player can crash on Android 9."
  echo "  ✓ $abi: the decoder's missing-window fix (patches/vlc/9006)"

  grep -qaF "AImageReader: pictures the GPU can read too" "$dir/libvlc.so" \
    || fail "$abi: libvlc.so lacks the decoder's GPU-readable pictures (patches/vlc/9008) — picture-in-picture and rotations show black."
  echo "  ✓ $abi: the decoder's GPU-readable pictures (patches/vlc/9008)"

  grep -qaF "resuming video from the input thread" "$dir/libvlc.so" \
    || fail "$abi: libvlc.so lacks the resume after a seek while paused (patches/vlc/9009) — play after a jump while paused keeps the picture frozen."
  echo "  ✓ $abi: the resume after a seek while paused (patches/vlc/9009)"

  grep -qaF "vlc-record-%Y-%m-%d-%Hh%Mm%Ss" "$dir/libvlc.so" \
    || fail "$abi: libvlc.so has no pattern for a recording's file name (patches/vlc/9010)."
  # ⚠ The pattern without the patch begins the same way and goes on with the stream's name.
  ! grep -qaF "%Hh%Mm%Ss-" "$dir/libvlc.so" \
    || fail "$abi: libvlc.so lacks the recording fix (patches/vlc/9010) — a recording's file is named by the stream's address, login and all."
  echo "  ✓ $abi: the recording fix (patches/vlc/9010)"

  grep -qaF "Write data extends beyond end of PDU" "$dir/libvlc.so" \
    || fail "$abi: libvlc.so carries an old libsmb2 (VLC patch 9011 brings 6.3.2) — a hostile network drive can crash the app."
  echo "  ✓ $abi: libsmb2 6.3.2 (VLC patch 9011)"

  grep -qaF ch.codebits.cobiplayer.nas "$dir/libvlc.so" \
    || fail "$abi: libvlc.so lacks the folder beside the proxy (patches/vlc/9012: no ch.codebits.cobiplayer.nas) — a profile with an own connection plays nothing from its network drive."
  grep -qaF "0123456789ABCDEFabcdef:." "$dir/libvlc.so" \
    || fail "$abi: libvlc.so takes any host for the folder beside the proxy (patches/vlc/9012: an encoded '/' or '@' names another drive)."
  grep -qaF "?#\%00%2E%2e%2F%2f%3F%3f%5C%5c" "$dir/libvlc.so" \
    || fail "$abi: libvlc.so opens another folder than the address says (patches/vlc/9012: a '#', %2F, %00 or \"..\" lead out of the one beside the proxy)."
  echo "  ✓ $abi: the one folder beside the app's proxy (patches/vlc/9012)"

  grep -qaF "Missing value for argument" "$dir/libvlc.so" \
    || fail "$abi: libvlc.so's libsmb2 ends the app at an smb:// address like …?sec (VLC patch 9013 brings upstream's fix)."
  echo "  ✓ $abi: an smb:// argument without its value is an error (VLC patch 9013)"

  grep -qaF "SDP refused: it would bypass the proxy" "$dir/libvlc.so" \
    || fail "$abi: libvlc.so opens sockets for an SDP body past the app's proxy (patches/vlc/9014: the rtp module)."
  grep -qaF "SDP refused (live555): it would bypass the proxy" "$dir/libvlc.so" \
    || fail "$abi: libvlc.so opens sockets for an SDP body past the app's proxy (patches/vlc/9014: the live555 module)."
  echo "  ✓ $abi: no SDP body beside the app's proxy (patches/vlc/9014)"

  # The module's description, and any of libdsm's NetBIOS functions (their names stand in its messages too).
  ! grep -qaE "libdsm SMB input|netbios_ns_" "$dir/libvlc.so" \
    || fail "$abi: libvlc.so speaks SMB 1 (libdsm; patches/libvlcjni/0006 leaves it out) — it asks the whole home network for a server's name."
  echo "  ✓ $abi: no SMB 1 (patches/libvlcjni/0006)"

  grep -qaF libvlc_media_player_signal "$dir/libvlcjni.so" \
    || fail "$abi: libvlcjni.so lacks the stop fix (patches/libvlcjni/0005) — stopping a stream that ends by itself can hang."
  echo "  ✓ $abi: the bindings' stop fix (patches/libvlcjni/0005)"

  for lib in $LIBS; do
    # Read whole first: `grep -q` in a pipe can end readelf early, and pipefail would then refuse.
    sections=$(${READELF:-readelf} -SW "$dir/$lib")
    grep -qw SYMTAB <<<"$sections" \
      || fail "$abi: $lib carries no symbol table (stripped) — a crash inside it would show bare addresses in Play Console (build.sh keeps it, task 8.6)."
  done
  echo "  ✓ $abi: every library with its symbol table (function names in crash traces)"
done
