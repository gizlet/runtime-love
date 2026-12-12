#!/bin/sh
# Compiles clean Cairo-free libtheoradec 1.2.0 and LÖVE 11.5 for ARM64 inside the
# Debian forky (20261208T000000Z) sysroot, linking Runtime 1's SDL2 2.32.10 ABI.
set -eu

out=$1
cpus=$(nproc 2>/dev/null || echo 4)
mkdir -p /tmp/sdl2 /tmp/theora-src /tmp/theora /tmp/love /tmp/love-install \
    /tmp/stage/bin /tmp/stage/lib /tmp/stage/doc/love /tmp/stage/doc/libtheora

tar -xzf /in/sdl2-dev.tar.gz -C /tmp/sdl2
tar -xzf /in/libtheora.tar.gz -C /tmp/theora-src --strip-components=1
tar -xzf /in/love.tar.gz -C /tmp/love --strip-components=1

# 1. Build libtheoradec without Debian's --enable-telemetry (which pulls in Cairo + X11).
cd /tmp/theora-src
./configure \
    --prefix=/tmp/theora \
    --disable-telemetry \
    --disable-encode \
    --disable-examples \
    --disable-doc \
    --disable-static \
    --enable-shared \
    CFLAGS="-O2 -ffile-prefix-map=/tmp/theora-src/=libtheora/" \
    LDFLAGS="-Wl,--as-needed -Wl,--enable-new-dtags" > /tmp/theora-configure.log 2>&1 || {
    tail -n 100 /tmp/theora-configure.log >&2
    exit 1
}
make -C lib -j"$cpus" > /tmp/theora-build.log 2>&1 || {
    tail -n 100 /tmp/theora-build.log >&2
    exit 1
}
{
    make -C lib install
    make -C include install
    make install-pkgconfigDATA
} > /tmp/theora-install.log 2>&1 || {
    tail -n 100 /tmp/theora-install.log >&2
    exit 1
}

theora_lib=$(find /tmp/theora/lib -maxdepth 1 -type f -name 'libtheoradec.so.*' | head -n 1)
[ -f "$theora_lib" ] || { echo "libtheoradec shared library missing in /tmp/theora/lib" >&2; ls -la /tmp/theora/lib >&2; exit 1; }
theora_soname=$(readelf -dW "$theora_lib" | sed -n 's/.*(SONAME).*\[\(.*\)\]/\1/p')
[ -n "$theora_soname" ] || { echo "libtheoradec missing SONAME" >&2; exit 1; }
if readelf -dW "$theora_lib" | grep -qE 'libcairo|libX11|libfontconfig'; then
    echo "ERROR: unexpected GUI dependency in libtheoradec:" >&2
    readelf -dW "$theora_lib" | grep '(NEEDED)' >&2
    exit 1
fi

# 2. Build LÖVE 11.5 against Runtime 1 SDL2 headers and forky libraries.
export PKG_CONFIG_PATH="/tmp/sdl2/lib/pkgconfig:/tmp/theora/lib/pkgconfig"
export PATH="/tmp/sdl2/bin:$PATH"

pkg-config --cflags --libs sdl2 theoradec luajit openal freetype2 vorbisfile libmodplug zlib

cd /tmp/love
./configure \
    --prefix=/usr \
    --libdir=/usr/lib \
    --with-lua=luajit \
    --with-luaversion=5.1 \
    --enable-mpg123 \
    --disable-sdltest \
    CFLAGS="-O2 -ffile-prefix-map=/tmp/love/=love/" \
    CXXFLAGS="-O2 -ffile-prefix-map=/tmp/love/=love/" \
    CPPFLAGS="-DLOVE_GRAPHICS_USE_OPENGLES=1" \
    LDFLAGS="-Wl,--as-needed -Wl,--enable-new-dtags -Wl,-rpath-link,/tmp/sdl2/lib -Wl,-rpath-link,/tmp/theora/lib" > /tmp/love-configure.log 2>&1 || {
    tail -n 120 /tmp/love-configure.log >&2
    tail -n 80 /tmp/love/config.log >&2 || true
    exit 1
}
make -j"$cpus" > /tmp/love-build.log 2>&1 || {
    tail -n 120 /tmp/love-build.log >&2
    exit 1
}
make DESTDIR=/tmp/love-install install > /tmp/love-install.log 2>&1 || {
    tail -n 120 /tmp/love-install.log >&2
    exit 1
}

love_bin=/tmp/love-install/usr/bin/love
love_lib=/tmp/love-install/usr/lib/liblove-11.5.so
[ -f "$love_bin" ] || { echo "compiled love binary missing" >&2; ls -la /tmp/love-install/usr/bin >&2; exit 1; }
[ -f "$love_lib" ] || { echo "compiled liblove-11.5.so missing" >&2; ls -la /tmp/love-install/usr/lib >&2; exit 1; }

strip --strip-unneeded -o /tmp/stage/bin/love "$love_bin"
chmod 0755 /tmp/stage/bin/love

strip --strip-unneeded -o /tmp/stage/lib/liblove-11.5.so "$love_lib"
chmod 0755 /tmp/stage/lib/liblove-11.5.so
ln -s liblove-11.5.so /tmp/stage/lib/liblove.so

theora_base=$(basename "$theora_lib")
strip --strip-unneeded -o "/tmp/stage/lib/$theora_base" "$theora_lib"
chmod 0755 "/tmp/stage/lib/$theora_base"
if [ "$theora_soname" != "$theora_base" ]; then
    ln -s "$theora_base" "/tmp/stage/lib/$theora_soname"
fi

for elf in /tmp/stage/bin/love /tmp/stage/lib/liblove-11.5.so "/tmp/stage/lib/$theora_base"; do
    readelf -h "$elf" | grep -q 'Machine:.*AArch64'
    echo "DT_NEEDED for $(basename "$elf"):"
    readelf -dW "$elf" | grep '(NEEDED)' || true
done

install -m 0644 /tmp/love/license.txt /tmp/stage/doc/love/copyright
install -m 0644 /tmp/theora-src/COPYING /tmp/stage/doc/libtheora/copyright

mkdir -p "$(dirname "/out/$out")"
tar --sort=name --owner=0 --group=0 --numeric-owner \
    --mtime="@$SOURCE_DATE_EPOCH" -I 'gzip -n' \
    -cf "/out/$out" -C /tmp/stage .
