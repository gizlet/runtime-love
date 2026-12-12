#!/bin/sh
# Packs LÖVE 11.5 (bin/love Runtime 1 launcher wrapper + lib/love.bin +
# lib/liblove-11.5.so + non-Runtime-1 shared libs), PortMaster compatibility
# symlinks, love.txt, and copyright notices into a deterministic runtime.sqfs
# with zero duplicate libc6/Mesa/ALSA/SDL2 libraries.
set -eu

out=$1
root=/tmp/runtime-root
stage=/tmp/payload
unpack=/tmp/debs-unpack
mkdir -p "$root/bin" "$root/lib" "$root/usr/bin" "$root/usr/share/doc" "$stage" "$unpack"

tar -xzf /in/payload.tar.gz -C "$stage"
install -m 0755 "$stage/bin/love" "$root/lib/love.bin"
cp -a "$stage/lib/." "$root/lib/"
cp -a "$stage/doc/." "$root/usr/share/doc/"

# Unpack pinned non-Runtime-1 Debian forky runtime dependencies.
for deb in /in/debs/*.deb; do
    [ -f "$deb" ] || continue
    dpkg-deb -x "$deb" "$unpack"
done

for libdir in "$unpack/usr/lib/aarch64-linux-gnu" "$unpack/lib/aarch64-linux-gnu"; do
    [ -d "$libdir" ] || continue
    for entry in "$libdir"/*.so*; do
        [ -e "$entry" ] || [ -L "$entry" ] || continue
        case "${entry##*/}" in
            libbrotlienc.so*) continue ;;
        esac
        cp -a "$entry" "$root/lib/"
    done
done

if [ -d "$unpack/usr/share/luajit-2.1" ]; then
    mkdir -p "$root/usr/share"
    cp -a "$unpack/usr/share/luajit-2.1" "$root/usr/share/"
fi
if [ -d "$unpack/etc/openal" ]; then
    mkdir -p "$root/etc"
    cp -a "$unpack/etc/openal" "$root/etc/"
fi
if [ -d "$unpack/usr/share/openal" ]; then
    mkdir -p "$root/usr/share"
    cp -a "$unpack/usr/share/openal" "$root/usr/share/"
fi

for doc in "$unpack"/usr/share/doc/*; do
    [ -d "$doc" ] || [ -L "$doc" ] || continue
    if [ -f "$doc/copyright" ]; then
        pkg=${doc##*/}
        mkdir -p "$root/usr/share/doc/$pkg"
        cp -L "$doc/copyright" "$root/usr/share/doc/$pkg/copyright"
        chmod 0644 "$root/usr/share/doc/$pkg/copyright"
    fi
done

for notice in /in/notices/*; do
    [ -f "$notice" ] || continue
    pkg=${notice##*/}
    mkdir -p "$root/usr/share/doc/$pkg"
    install -m 0644 "$notice" "$root/usr/share/doc/$pkg/copyright"
done

# Launcher wrapper at bin/love: always starts lib/love.bin through Gizlet OS
# Runtime 1's ld-linux-aarch64.so.1 (or gizlet-run) so it never depends on a
# host /lib/ld-linux-aarch64.so.1 interpreter or host glibc.
cat > "$root/bin/love" <<'EOF'
#!/bin/sh
# SPDX-License-Identifier: MIT
# Gizlet OS Runtime 1 launcher wrapper for LÖVE 11.5.
set -eu

self=$0
if command -v readlink >/dev/null 2>&1 && resolved=$(readlink -f "$self" 2>/dev/null); then
    self=$resolved
fi
bin_dir=$(CDPATH='' cd -- "$(dirname -- "$self")" && pwd)
runtime_dir=$(CDPATH='' cd -- "$bin_dir/.." && pwd)
love_elf="$runtime_dir/lib/love.bin"

rt1="${GIZLET_RUNTIME_1:-/data/device/runtime/1}"
loader="$rt1/lib/ld-linux-aarch64.so.1"

extra_libs=${LD_LIBRARY_PATH:-}
while [ "${extra_libs#:}" != "$extra_libs" ]; do extra_libs=${extra_libs#:}; done
while [ "${extra_libs%:}" != "$extra_libs" ]; do extra_libs=${extra_libs%:}; done
if [ -n "$extra_libs" ]; then
    lib_path="$rt1/lib:$extra_libs:$runtime_dir/lib"
else
    lib_path="$rt1/lib:$runtime_dir/lib"
fi

if [ -x "$loader" ]; then
    if [ -d "$rt1/share/glvnd/egl_vendor.d" ] && [ -z "${__EGL_VENDOR_LIBRARY_DIRS:-}" ]; then
        export __EGL_VENDOR_LIBRARY_DIRS="$rt1/share/glvnd/egl_vendor.d"
    fi
    if [ -d "$rt1/lib/dri" ] && [ -z "${LIBGL_DRIVERS_PATH:-}" ]; then
        export LIBGL_DRIVERS_PATH="$rt1/lib/dri"
    fi
    if [ -d "$rt1/lib/gbm" ] && [ -z "${GBM_BACKENDS_PATH:-}" ]; then
        export GBM_BACKENDS_PATH="$rt1/lib/gbm"
    fi
    if [ -d "$rt1/share/alsa" ]; then
        [ -n "${ALSA_CONFIG_DIR:-}" ] || export ALSA_CONFIG_DIR="$rt1/share/alsa"
        [ -n "${ALSA_CONFIG_PATH:-}" ] || export ALSA_CONFIG_PATH="$rt1/share/alsa/alsa.conf"
    fi
    exec "$loader" --argv0 "$0" --library-path "$lib_path" "$love_elf" "$@"
fi

if [ -x "$rt1/bin/gizlet-run" ]; then
    export LD_LIBRARY_PATH="$lib_path"
    exec "$rt1/bin/gizlet-run" "$love_elf" "$@"
fi

printf 'love: Gizlet OS Runtime 1 loader not found at %s\n' "$loader" >&2
exit 127
EOF
chmod 0755 "$root/bin/love"

# PortMaster compatibility symlinks (all relative, zero cycles; all route
# through the bin/love Runtime 1 launcher wrapper).
for name in love love.aarch64 love_11.5 love_11.4; do
    ln -s bin/love "$root/$name"
done
ln -s love "$root/bin/love.aarch64"
ln -s ../../bin/love "$root/usr/bin/love"
ln -s lib "$root/libs.aarch64"

cat > "$root/love.txt" <<'EOF'
#!/bin/bash
# SPDX-License-Identifier: MIT
# PortMaster runtime environment helper for Gizlet OS LÖVE 11.5 runtime.

export LOVE_VERSION="11.5"
_gizlet_love_dir="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]:-$0}")" && pwd)"
if [ -x "$_gizlet_love_dir/love.aarch64" ]; then
    export RUNTIME_DIR="$_gizlet_love_dir"
else
    export RUNTIME_DIR="${controlfolder:-/opt/tools/PortMaster}/runtimes/love_${LOVE_VERSION}"
fi
unset _gizlet_love_dir

export LOVE_GPTK="love.${DEVICE_ARCH:-aarch64}"
export LOVE_BINARY="$RUNTIME_DIR/love.${DEVICE_ARCH:-aarch64}"
export LOVE_RUN="$LOVE_BINARY"
EOF
chmod 0644 "$root/love.txt"

# Normalize ELF DT_RUNPATH on lib/love.bin and all bundled shared libraries to
# $ORIGIN so sibling libraries in lib/ resolve after Runtime 1's --library-path,
# with zero leaked build paths and zero legacy DT_RPATH entries.
for elf in "$root/lib/love.bin" "$root"/lib/*.so*; do
    [ -f "$elf" ] && [ ! -L "$elf" ] || continue
    patchelf --remove-rpath "$elf"
    patchelf --set-rpath '$ORIGIN' "$elf"
done

for elf in "$root/lib/love.bin" "$root"/lib/*.so*; do
    [ -f "$elf" ] && [ ! -L "$elf" ] || continue
    dyn=$(readelf -dW "$elf")
    if printf '%s\n' "$dyn" | grep -q '(RPATH)'; then
        echo "ERROR: legacy DT_RPATH in $elf:" >&2
        printf '%s\n' "$dyn" | grep '(RPATH)' >&2
        exit 1
    fi
    runpath=$(printf '%s\n' "$dyn" | sed -n 's/.*(RUNPATH).*\[\(.*\)\]/\1/p')
    if [ "$runpath" != '$ORIGIN' ]; then
        echo "ERROR: unexpected DT_RUNPATH '$runpath' (expected '\$ORIGIN') in $elf" >&2
        exit 1
    fi
    if printf '%s\n' "$dyn" | grep -qE '\(NEEDED\).*\[(libcairo|libX11|libGL\.so|libGLX)'; then
        echo "ERROR: unexpected GUI/desktop GL dependency in $elf:" >&2
        printf '%s\n' "$dyn" | grep '(NEEDED)' >&2
        exit 1
    fi
done

chmod -R u-s,g-s "$root"

# Assert zero forbidden Runtime 1 system libraries are bundled in runtime.sqfs.
forbidden=$(find "$root" \( \( -type f -o -type l \) \( \
    -name 'libc.so*' -o -name 'ld-linux-aarch64.so*' -o \
    -name 'libm.so*' -o -name 'libmvec.so*' -o -name 'libpthread.so*' -o \
    -name 'libdl.so*' -o -name 'librt.so*' -o -name 'libresolv.so*' -o \
    -name 'libutil.so*' -o -name 'libanl.so*' -o -name 'libBrokenLocale.so*' -o \
    -name 'libnss_*.so*' -o -name 'libnsl*.so*' -o -name 'libthread_db*.so*' -o \
    -name 'libstdc++*' -o -name 'libgcc_s*' -o -name 'libz.so*' -o \
    -name 'libEGL*' -o -name 'libGLES*' -o -name 'libGLX*' -o \
    -name 'libOpenGL*' -o -name 'libGLdispatch*' -o -name 'libglvnd*' -o \
    -name 'libgbm*' -o -name 'libdrm*' -o -name 'libgallium*' -o \
    -name 'libglapi*' -o -name 'libLLVM*' -o \
    -name 'libasound*' -o -name 'libSDL2*' -o -name 'libSDL3*' -o -name 'libSDL*' -o \
    -name 'libudev*' -o -name 'libwayland*' \
\) \) -o -type d -name 'dri' -o -type d -name 'gconv' -o -type d -name 'alsa-lib')
if [ -n "$forbidden" ]; then
    echo "ERROR: forbidden system libraries present in runtime.sqfs:" >&2
    echo "$forbidden" >&2
    exit 1
fi

abs_links=$(find "$root" -type l -lname '/*')
[ -z "$abs_links" ] || { echo "ERROR: absolute symlinks in runtime.sqfs: $abs_links" >&2; exit 1; }

for req in \
    bin/love \
    lib/love.bin \
    love \
    love.aarch64 \
    love_11.5 \
    love_11.4 \
    bin/love.aarch64 \
    usr/bin/love \
    libs.aarch64 \
    love.txt \
    lib/liblove-11.5.so \
    lib/libluajit-5.1.so.2 \
    lib/libopenal.so.1 \
    lib/libfreetype.so.6 \
    lib/libpng16.so.16 \
    lib/libogg.so.0 \
    lib/libvorbis.so.0 \
    lib/libvorbisfile.so.3 \
    lib/libtheoradec.so.2 \
    lib/libmpg123.so.0 \
    lib/libmodplug.so.1 \
    usr/share/doc/love/copyright \
    usr/share/doc/libtheora/copyright \
    usr/share/doc/runtime-love/copyright; do
    [ -e "$root/$req" ] || { echo "ERROR: missing $req in runtime.sqfs" >&2; exit 1; }
done

epoch=$SOURCE_DATE_EPOCH
find "$root" -exec touch -h -d "@$epoch" {} +
unset SOURCE_DATE_EPOCH
mkdir -p "$(dirname "/out/$out")"
mksquashfs "$root" "/out/$out" -comp zstd -noappend -no-xattrs -all-root \
    -all-time "$epoch" -mkfs-time "$epoch" -no-progress -quiet
