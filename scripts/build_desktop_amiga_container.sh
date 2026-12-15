#!/bin/sh
# Inside the pinned amigadev/crosstools image of TARGET (started by
# scripts/build_desktop_amiga.sh, repository at /work): build a static SDL2
# where the image has none, compile the SQLite amalgamation, and link the
# desktop with scripts/build_desktop.sh. Wena's own sources keep
# -std=c89 -pedantic-errors -Werror; SDL2 and SQLite get what they need.
#
#   sh scripts/build_desktop_amiga_container.sh TARGET OUTPUT_EXECUTABLE
set -eu
root_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
if [ "$#" -ne 2 ]; then
  echo "Usage: scripts/build_desktop_amiga_container.sh TARGET OUTPUT_EXECUTABLE" >&2
  exit 2
fi
target=$1
output=$2
work="$root_dir/.tools/release/$target"
cache="$root_dir/.tools/cache"
jobs=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)
fetch() { python3 "$root_dir/scripts/fetch_release_dependency.py" "$1" "$cache"; }
case "$target" in
  amigaos4-ppc)
    # newlib, the C library AmigaOS 4 ships as newlib.library; -static keeps
    # every ELF shared object (SDL2-2.30.so, libc.so) out of the executable.
    # This newlib declares fdopen(), fileno() and the rest of POSIX only
    # without __STRICT_ANSI__, which -std=c89 defines; the language stays C89.
    cc=ppc-amigaos-gcc
    cflags=-U__STRICT_ANSI__
    # Stripped after linking: this ld fails the final link with -s
    # ("Invalid operation").
    ldflags=-static
    strip=ppc-amigaos-strip
    sqlite_cflags=
    ;;
  aros-amd64|aros-i386|aros-arm64)
    # Under -std=c89 (__STRICT_ANSI__) AROS's headers hide the POSIX layer the
    # file code needs; _XOPEN_SOURCE restores what they give by default, and
    # inline/restrict/asm are spelled as GNU C89 spells them for the posixc
    # and proto/dos.h inline headers. The x86-64 image's gcc has no include
    # path of its own; the midwan/aros-compiler ones have theirs built in.
    case "$target" in
      aros-amd64) tools=x86_64-aros; cc="x86_64-aros-gcc --sysroot=/opt/x86_64-aros" ;;
      aros-i386) tools=i386-aros; cc=i386-aros-gcc ;;
      aros-arm64) tools=aarch64-aros; cc=aarch64-aros-gcc ;;
    esac
    cflags="-D_XOPEN_SOURCE=500 -Dinline=__inline__ -Drestrict=__restrict__ -Dasm=__asm__"
    # Not stripped: an AROS executable is a relocatable object, and the
    # loader needs its relocation symbols.
    ldflags=
    strip=
    sqlite_cflags=-D_XOPEN_SOURCE=500
    ;;
  amigaos-m68k|amigaos-m68k-aga)
    # 68040 with its FPU, libnix (-mcrt=nix20, AmigaOS 2.0+ C library), as
    # the image's CMake toolchain file builds SDL2. libnix's headers declare
    # static inline functions; __inline__ is how C89 spells it.
    cc="m68k-amigaos-gcc -mcrt=nix20 -m68040 -mhard-float"
    cflags=-Dinline=__inline__
    # The AGA build draws into its own 32-bit frame and maps it onto an
    # 8-bit palette (client/desktop.c, client/platform/aga_palette.c).
    if [ "$target" = amigaos-m68k-aga ]; then cflags="$cflags -DWENA_AMIGA_AGA=1"; fi
    # libnix grows the stack to __stack (client/desktop.c) only when its
    # swapstack module is linked, and nothing else refers to it.
    ldflags="-s -Wl,-u,___stkswap"
    strip=
    sqlite_cflags=
    ;;
  *)
    echo "unknown Amiga desktop target: $target" >&2
    exit 2
    ;;
esac
mkdir -p "$work" "$(dirname -- "$output")"
TMPDIR="$work/tmp"
export TMPDIR
mkdir -p "$TMPDIR"

# SDL2, static, with only what Wena uses where we build it ourselves.
case "$target" in
  amigaos4-ppc)
    # The image's SDL2 2.30.5, built for newlib; its static archive.
    sdl_cflags="-isystem /opt/ppc-amigaos/usr/include/SDL2"
    sdl_libs=/opt/ppc-amigaos/usr/lib/libSDL2.a
    test -f "$sdl_libs"
    ;;
  aros-amd64|aros-i386|aros-arm64)
    if [ ! -f "$work/sdl/libSDL2.a" ] ||
       ! cmp -s "$work/sources/sdl-src/include/SDL_config_aros.h" "$work/sdl-src/include/SDL_config_aros.h" ||
       ! cmp -s "$work/sources/sdl-src/src/video/aros/SDL_arosevents.c" "$work/sdl-src/src/video/aros/SDL_arosevents.c" ||
       ! cmp -s "$work/sources/sdl-src/src/video/aros/SDL_arosmodes.c" "$work/sdl-src/src/video/aros/SDL_arosmodes.c" ||
       ! cmp -s "$work/sources/sdl-src/src/video/aros/SDL_aroswindow.c" "$work/sdl-src/src/video/aros/SDL_aroswindow.c"; then
      rm -rf "$work/sdl-src" "$work/sdl"
      mkdir -p "$work/sdl/obj"
      # AROS's SDL2 port applied on the host (scripts/prepare_amiga_sources.py:
      # no OpenGL - Wena draws with SDL's software renderer and gl.library
      # would be needed otherwise - and SDL's own iconv, wcslen and wcscmp).
      test -f "$work/sources/sdl-src/SDL2_static.c"
      cp -R "$work/sources/sdl-src" "$work/sdl-src"

      # The static library SDL2_static of AROS's SDL2/main/mmakefile.src:
      # its FILES, SDL2AROSCOREFILES and SDL2AROSHWFILES, less render/opengl
      # and SDL_arosopengl, plus SDL2_static.c (-DSDL2_AROS_STATIC).
      # ADATE is the build date the About requester shows; the AROS port's
      # commit date keeps the build reproducible.
      sdl_files="atomic/SDL_atomic atomic/SDL_spinlock audio/SDL_audio audio/SDL_audiocvt
        audio/SDL_audiodev audio/SDL_audiotypecvt audio/SDL_mixer audio/SDL_wave cpuinfo/SDL_cpuinfo
        events/imKStoUCS events/SDL_clipboardevents events/SDL_displayevents events/SDL_dropevents
        events/SDL_events events/SDL_gesture events/SDL_keyboard events/SDL_keysym_to_scancode
        events/SDL_mouse events/SDL_quit events/SDL_scancode_tables events/SDL_touch
        events/SDL_windowevents file/SDL_rwops haptic/SDL_haptic hidapi/SDL_hidapi
        joystick/controller_type joystick/SDL_gamecontroller joystick/SDL_joystick
        joystick/SDL_steam_virtual_gamepad locale/SDL_locale misc/SDL_url power/SDL_power
        render/SDL_d3dmath render/SDL_render render/SDL_yuv_sw render/software/SDL_blendfillrect
        render/software/SDL_blendline render/software/SDL_blendpoint render/software/SDL_drawline
        render/software/SDL_drawpoint render/software/SDL_render_sw render/software/SDL_rotate
        render/software/SDL_triangle SDL_assert SDL_dataqueue SDL_error SDL_guid SDL_hints SDL_list
        SDL_log SDL_utils sensor/SDL_sensor stdlib/SDL_malloc stdlib/SDL_crc16 stdlib/SDL_crc32
        stdlib/SDL_iconv stdlib/SDL_mslibc stdlib/SDL_qsort stdlib/SDL_stdlib stdlib/SDL_string
        stdlib/SDL_strtokr thread/generic/SDL_syscond thread/generic/SDL_systls thread/SDL_thread
        timer/SDL_timer video/dummy/SDL_nullevents video/dummy/SDL_nullframebuffer
        video/dummy/SDL_nullvideo video/SDL_blit video/SDL_blit_0 video/SDL_blit_1 video/SDL_blit_A
        video/SDL_blit_auto video/SDL_blit_copy video/SDL_blit_N video/SDL_blit_slow video/SDL_bmp
        video/SDL_clipboard video/SDL_egl video/SDL_fillrect video/SDL_pixels video/SDL_rect
        video/SDL_RLEaccel video/SDL_shape video/SDL_stretch video/SDL_surface video/SDL_video
        video/SDL_vulkan_utils video/SDL_yuv video/yuv2rgb/yuv_rgb_lsx video/yuv2rgb/yuv_rgb_sse
        video/yuv2rgb/yuv_rgb_std SDL
        core/aros/SDL_cpu filesystem/aros/SDL_sysfilesystem locale/aros/SDL_syslocale
        misc/amigaos/SDL_sysurl misc/aros/SDL_getenv misc/aros/SDL_misc thread/aros/SDL_sysmutex
        thread/aros/SDL_syssem thread/aros/SDL_systhread timer/aros/SDL_systimer
        video/aros/SDL_arosclipboard video/aros/SDL_arosevents video/aros/SDL_arosframebuffer
        video/aros/SDL_aroskeyboard video/aros/SDL_arosmessagebox video/aros/SDL_arosmodes
        video/aros/SDL_arosmouse video/aros/SDL_arosshape video/aros/SDL_arosvideo
        video/aros/SDL_aroswindow
        audio/dummy/SDL_dummyaudio haptic/dummy/SDL_syshaptic
        joystick/aros/SDL_sysjoystick power/aros/SDL_syspower sensor/dummy/SDL_dummysensor"
      for file in SDL2_static $(printf 'src/%s ' $sdl_files); do
        $cc -std=gnu99 -O2 -DSDL2_AROS_STATIC -D_GNU_SOURCE=1 -DADATE=\"13.09.2026\" \
          -I"$work/sdl-src/include" -I"$work/sdl-src" -I"$work/sdl-src/src" \
          -c "$work/sdl-src/$file.c" -o "$work/sdl/obj/$(echo "$file" | tr / _).o"
      done
      "$tools-ar" rcs "$work/sdl/libSDL2.a.part" "$work"/sdl/obj/*.o
      mv "$work/sdl/libSDL2.a.part" "$work/sdl/libSDL2.a"
    fi
    sdl_cflags="-isystem $work/sdl-src/include"
    sdl_libs="$work/sdl/libSDL2.a"
    ;;
  amigaos-m68k|amigaos-m68k-aga)
    # A kept build is reused only when it was made with today's patches.
    patches_sum=$(cat "$root_dir"/scripts/patches/sdl2-amigaos3-*.patch | sha256sum | cut -d' ' -f1)
    if [ ! -f "$work/sdl/lib/libSDL2.a" ] || [ "$(cat "$work/sdl/patches.sha256" 2>/dev/null)" != "$patches_sum" ]; then
      rm -rf "$work/sdl-src" "$work/sdl-build" "$work/sdl"
      mkdir -p "$work/sdl-src"
      tar -xzf "$(fetch sdl2-amigaos3)" -C "$work/sdl-src" --strip-components=1
      # RTG: no AGA chunky-to-planar. AGA: SDL's AGA path, for a 640x512
      # 8-bit screen (40960 bytes a bitplane), with Wena's patch that uses
      # the Kalms c2p only when the screen's planes are laid out as it
      # writes them and graphics.library's WriteChunkyPixels otherwise.
      # The c2p is assembled with vasm; without it the build still works,
      # through WriteChunkyPixels alone.
      # Both: a window on the Workbench screen is drawn into its own
      # RastPort, where the layers place and clip it, and its mouse counts
      # from the inner area (the fork wrote the screen's top-left corner).
      (cd "$work/sdl-src" && patch -p1 -s < "$root_dir/scripts/patches/sdl2-amigaos3-window.patch")
      aga_options="-DSDL_AMIGAOS3_AGA=OFF"
      if [ "$target" = amigaos-m68k-aga ]; then
        (cd "$work/sdl-src" && patch -p1 -s < "$root_dir/scripts/patches/sdl2-amigaos3-aga.patch")
        if command -v vasmm68k_mot >/dev/null 2>&1; then
          aga_options="-DSDL_AMIGAOS3_AGA=ON -DSDL_AMIGAOS3_C2P_BPLSIZE=40960"
        else
          echo "vasmm68k_mot not found: AGA frames go through WriteChunkyPixels only" >&2
        fi
      fi
      # DevilutionX's AmigaOS 3 options (68040, hard FPU, -fbbb=- turns off
      # the m68k-specific optimiser pass), static, and none of the
      # subsystems Wena does not use.
      cmake -S "$work/sdl-src" -B "$work/sdl-build" -G Ninja -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_INSTALL_PREFIX="$work/sdl" -DM68K_CPU=68040 -DM68K_FPU=hard \
        "-DM68K_COMMON=-s -fbbb=- -ffast-math" -DSDL_SHARED=OFF -DSDL_STATIC=ON \
        -DSDL_TEST=OFF -DSDL_TESTS=OFF -DSDL_AMIGAOS3_LIBRARY=OFF $aga_options \
        -DSDL_AUDIO=OFF -DSDL_JOYSTICK=OFF -DSDL_HAPTIC=OFF -DSDL_HIDAPI=OFF \
        -DSDL_SENSOR=OFF -DSDL_POWER=OFF > "$work/sdl-configure.log" 2>&1 ||
        { tail -40 "$work/sdl-configure.log" >&2; exit 1; }
      cmake --build "$work/sdl-build" -j "$jobs" > "$work/sdl-make.log" 2>&1 ||
        { tail -40 "$work/sdl-make.log" >&2; exit 1; }
      cmake --build "$work/sdl-build" --target install > "$work/sdl-install.log" 2>&1 ||
        { tail -40 "$work/sdl-install.log" >&2; exit 1; }
      printf '%s\n' "$patches_sum" > "$work/sdl/patches.sha256"
    fi
    sdl_cflags="-isystem $work/sdl/include/SDL2"
    sdl_libs="$(sh "$work/sdl/bin/sdl2-config" --static-libs)"
    ;;
esac

# SQLite, one object from the amalgamation, plus server/sqlite_amiga_vfs.c.
#   THREADSAFE=0          single-threaded desktop; libnix has no threads.
#   OMIT_LOAD_EXTENSION   no dlopen() on these systems.
#   DQS=0                 as every other release build.
#   OMIT_WAL              WAL needs shared memory and fcntl() locks, which
#                         these C libraries do not have; Wena's
#                         "PRAGMA journal_mode=WAL" then keeps the rollback
#                         journal (DELETE), and wal_checkpoint is a no-op.
#   MAX_MMAP_SIZE=0       no mmap().
#   TEMP_STORE=3, STMTJRNL_SPILL=-1
#                         temporary tables, sorts and statement journals in
#                         memory: the unix VFS would put temporary files in
#                         /var/tmp, /tmp or ".", none of them AmigaDOS paths.
#   DISABLE_DIRSYNC       AmigaDOS has no directory fsync().
#   HAVE_NANOSLEEP=0      not declared by every one of these C libraries;
#                         sleep() instead (no locks, so SQLite never waits).
#   fchmod, fchown        no-ops in sqlite_amiga_vfs.c: AmigaDOS has no
#                         Unix owners or modes (and libnix no such calls).
#   USE_PREAD, pread, pwrite
#                         reads and writes at an offset through
#                         sqlite_amiga_vfs.c, declared by sqlite_amiga_io.h:
#                         AmigaDOS cannot seek past the end of a file and
#                         libnix's lseek() fills the gap with stray bytes,
#                         which turned a new wekan.sqlite into 24 bytes of
#                         garbage. These never seek past the end.
#   EXTRA_INIT            registers the "amiga" VFS (unix-none, AmigaDOS
#                         names) as the default, see sqlite_amiga_vfs.c.
sqlite_dir="$work/sqlite"
rm -rf "$sqlite_dir"
mkdir -p "$sqlite_dir"
# Extracted on the host (scripts/prepare_amiga_sources.py).
cp "$work/sources/sqlite3.c" "$work/sources/sqlite3.h" "$sqlite_dir/"
$cc -O2 $sqlite_cflags -DSQLITE_THREADSAFE=0 -DSQLITE_OMIT_LOAD_EXTENSION -DSQLITE_DQS=0 \
  -DSQLITE_OMIT_WAL -DSQLITE_MAX_MMAP_SIZE=0 -DSQLITE_TEMP_STORE=3 -DSQLITE_STMTJRNL_SPILL=-1 \
  -DSQLITE_DISABLE_DIRSYNC -DHAVE_NANOSLEEP=0 -Dfchmod=wena_sqlite_fchmod \
  -Dfchown=wena_sqlite_fchown -DSQLITE_EXTRA_INIT=wena_sqlite_amiga_init \
  -DUSE_PREAD -Dpread=wena_sqlite_pread -Dpwrite=wena_sqlite_pwrite \
  -include "$root_dir/server/sqlite_amiga_io.h" \
  -c "$sqlite_dir/sqlite3.c" -o "$sqlite_dir/sqlite3.o"
$cc -std=c89 -pedantic-errors -Wall -Wextra -Werror -O2 $cflags -isystem "$sqlite_dir" \
  -c "$root_dir/server/sqlite_amiga_vfs.c" -o "$sqlite_dir/sqlite_amiga_vfs.o"

WENA_CC=$cc \
WENA_SDL_CFLAGS=$sdl_cflags \
WENA_SDL_LIBS=$sdl_libs \
WENA_SQLITE_CFLAGS="-isystem $sqlite_dir" \
WENA_SQLITE_LIBS="$sqlite_dir/sqlite3.o $sqlite_dir/sqlite_amiga_vfs.o" \
WENA_LDFLAGS=$ldflags \
WENA_CFLAGS="-O2 $cflags" \
  sh "$root_dir/scripts/build_desktop.sh" "$output"
if [ -n "$strip" ]; then "$strip" "$output"; fi

# Prove it: the executable format each system loads, and no shared library.
magic=$(od -An -tx1 -N6 "$output" | tr -d ' \n')
case "$target" in
  amigaos-m68k|amigaos-m68k-aga)
    # HUNK_HEADER: AmigaOS loadseg()ble executable.
    test "${magic%????}" = 000003f3 || { echo "$output: not a HUNK executable ($magic)" >&2; exit 1; }
    ;;
  amigaos4-ppc)
    # ELF, 32-bit, big-endian, PowerPC executable, no dynamic section.
    test "$magic" = 7f454c460102 || { echo "$output: not ELF32 big-endian ($magic)" >&2; exit 1; }
    ppc-amigaos-readelf -h "$output" | grep -Eq 'Machine:[[:space:]]+PowerPC$'
    ppc-amigaos-readelf -h "$output" | grep -Eq 'Type:[[:space:]]+EXEC'
    if ppc-amigaos-readelf -d "$output" | grep -q NEEDED; then
      echo "$output: needs shared objects" >&2; ppc-amigaos-readelf -d "$output" >&2; exit 1
    fi
    ;;
  aros-amd64|aros-i386|aros-arm64)
    # ELF of the CPU the name says - 64-bit little-endian for x86-64 and
    # AArch64, 32-bit for i386 - and a relocatable object, which is what
    # AROS loads; nothing is resolved at run time but the OS's libraries.
    case "$target" in
      aros-amd64) want_magic=7f454c460201; want_machine='Advanced Micro Devices X86-64' ;;
      aros-i386) want_magic=7f454c460101; want_machine='Intel 80386' ;;
      aros-arm64) want_magic=7f454c460201; want_machine='AArch64' ;;
    esac
    test "$magic" = "$want_magic" || { echo "$output: not the ELF of $target ($magic)" >&2; exit 1; }
    "$tools-readelf" -h "$output" | grep -Eq "Machine:[[:space:]]+$want_machine"
    "$tools-readelf" -h "$output" | grep -Eq 'Type:[[:space:]]+REL'
    if "$tools-readelf" -d "$output" 2>/dev/null | grep -q NEEDED; then
      echo "$output: needs shared objects" >&2; exit 1
    fi
    if "$tools-nm" -u "$output" | grep -Eiq 'SDL_|sqlite3_'; then
      echo "$output: unresolved SDL or SQLite symbols" >&2; exit 1
    fi
    ;;
esac
rm -rf "$TMPDIR"
echo "$output"
