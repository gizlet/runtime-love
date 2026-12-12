#!/bin/bash
# Smoke verification for runtime.sqfs inside the forky VM/namespace:
#   1. Unpacks runtime.sqfs and asserts zero duplicate libc6 / Mesa / ALSA / SDL2.
#   2. Verifies LÖVE 11.5 binary, PortMaster symlinks, bundled libs, and notices.
#   3. Unpacks Runtime 1 fixture and verifies zero unresolved dynamic symbols for
#      bin/love and every bundled shared library (both with --library-path=$rt1/lib
#      alone via $ORIGIN RUNPATH and with $rt1/lib:$rootfs/lib).
#   4. Runs love --version and a headless .love game (conf.lua with
#      t.modules.window = false + Lua execution writing output) under non-root
#      UID 20001 / GID 20001 with NoNewPrivs=1 against the Runtime 1 fixture.
set -eu

sqfs=$1
rt1_tar=$2

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
chmod 0755 "$work"

rootfs="$work/rootfs"
rt1="$work/rt1"
mkdir -p "$rt1"

unsquashfs -q -d "$rootfs" "$sqfs"
tar -xzf "$rt1_tar" -C "$rt1"
chmod -R a+rX,go-w "$rootfs" "$rt1"

forbidden=$(find "$rootfs" \( \( -type f -o -type l \) \( \
    -name 'libc.so*' -o -name 'ld-linux-aarch64.so*' -o \
    -name 'libm.so*' -o -name 'libmvec.so*' -o -name 'libpthread.so*' -o \
    -name 'libdl.so*' -o -name 'librt.so*' -o -name 'libresolv.so*' -o \
    -name 'libstdc++*' -o -name 'libgcc_s*' -o -name 'libz.so*' -o \
    -name 'libEGL*' -o -name 'libGLES*' -o -name 'libGLX*' -o \
    -name 'libOpenGL*' -o -name 'libGLdispatch*' -o -name 'libglvnd*' -o \
    -name 'libgbm*' -o -name 'libdrm*' -o -name 'libgallium*' -o \
    -name 'libglapi*' -o -name 'libLLVM*' -o \
    -name 'libasound*' -o -name 'libSDL2*' -o -name 'libSDL3*' -o -name 'libSDL*' -o \
    -name 'libudev*' -o -name 'libwayland*' \
\) \) -o -type d -name 'dri' -o -type d -name 'gconv' -o -type d -name 'alsa-lib')
[ -z "$forbidden" ] || { echo "FAIL: forbidden system libraries in runtime.sqfs: $forbidden" >&2; exit 1; }

for req in \
    bin/love \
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
    [ -e "$rootfs/$req" ] || { echo "FAIL: missing $req in runtime.sqfs" >&2; exit 1; }
done

# Verify dynamic resolution of bin/love using Runtime 1 alone ($ORIGIN RUNPATH resolves lib/).
ld_out=$("$rt1/lib/ld-linux-aarch64.so.1" --library-path "$rt1/lib" --list "$rootfs/bin/love" 2>&1) || {
    echo "$ld_out" >&2
    exit 1
}
echo "=== bin/love dynamic resolution (Runtime 1 + \$ORIGIN RUNPATH) ==="
echo "$ld_out"
if printf '%s\n' "$ld_out" | grep -q 'not found'; then
    echo "FAIL: unresolved dynamic symbols in bin/love" >&2
    exit 1
fi
for rt1_lib in libSDL2-2.0.so.0 libc.so.6 libstdc++.so.6 libz.so.1; do
    if ! printf '%s\n' "$ld_out" | grep -Fq "$rt1_lib => $rt1/lib/$rt1_lib"; then
        echo "FAIL: expected $rt1_lib to resolve from Runtime 1 ($rt1/lib/$rt1_lib)" >&2
        exit 1
    fi
done

# Verify every bundled ELF binary and shared library has 0 unresolved dependencies
# and does not fall back to the host /usr/lib outside Runtime 1 and runtime.sqfs/lib.
for elf in "$rootfs/bin/love" "$rootfs"/lib/*.so*; do
    [ -f "$elf" ] && [ ! -L "$elf" ] || continue
    out=$("$rt1/lib/ld-linux-aarch64.so.1" --library-path "$rt1/lib:$rootfs/lib" --list "$elf" 2>&1) || {
        echo "FAIL: ld.so --list failed for $elf:" >&2
        echo "$out" >&2
        exit 1
    }
    if printf '%s\n' "$out" | grep -q 'not found'; then
        echo "FAIL: unresolved dynamic symbols in $elf:" >&2
        echo "$out" >&2
        exit 1
    fi
    leaked=$(printf '%s\n' "$out" | awk '/=> \// {print $3}' | grep -Ev "^($rt1/lib/|$rootfs/lib/)" || true)
    if [ -n "$leaked" ]; then
        echo "FAIL: $elf resolved libraries outside Runtime 1 and runtime.sqfs/lib:" >&2
        echo "$leaked" >&2
        exit 1
    fi
done

# Build a minimal headless .love archive (t.modules.window = false) exercising LuaJIT,
# love.filesystem, love.data, love.math, love.physics, and stdout + file output.
python3 - "$work/smoke.love" <<'PY'
import sys, zipfile

conf_lua = """\
function love.conf(t)
    t.identity = "gizlet-love-smoke"
    t.modules.window = false
    t.modules.graphics = false
    t.modules.audio = true
    t.modules.font = true
    t.modules.joystick = false
    t.modules.keyboard = false
    t.modules.mouse = false
    t.modules.touch = false
    t.modules.sound = true
    t.modules.video = true
    t.modules.data = true
    t.modules.math = true
    t.modules.physics = true
end
"""

main_lua = """\
function love.load()
    local major, minor, rev, codename = love.getVersion()
    assert(major == 11 and minor == 5, "unexpected LOVE version: " .. tostring(major) .. "." .. tostring(minor))
    assert(jit and jit.version, "LuaJIT expected")

    local status_file = assert(io.open("/proc/self/status", "r"))
    local status = status_file:read("*a")
    status_file:close()
    local uid = status:match("Uid:%s*(%d+)")
    local nnp = status:match("NoNewPrivs:%s*(%d+)")
    assert(uid == "20001", "expected UID 20001, got " .. tostring(uid))
    assert(nnp == "1", "expected NoNewPrivs=1, got " .. tostring(nnp))

    local compressed = love.data.compress("string", "zlib", "gizlet-runtime-love-smoke")
    local restored = love.data.decompress("string", "zlib", compressed)
    assert(restored == "gizlet-runtime-love-smoke", "zlib roundtrip failed")

    local rasterizer = love.font.newRasterizer(12)
    assert(rasterizer:getHeight() > 0, "FreeType rasterizer failed")

    local sound_data = love.sound.newSoundData(4410, 44100, 16, 1)
    local source = love.audio.newSource(sound_data)
    assert(source:getDuration("seconds") > 0, "OpenAL source failed")

    local world = love.physics.newWorld(0, 9.81, true)
    world:update(1 / 60)
    world:destroy()

    local noise = love.math.noise(1.25, 2.5)
    assert(type(noise) == "number", "love.math.noise failed")

    local payload = string.format(
        "LOVE_SMOKE_OK version=%d.%d.%d jit=%s uid=%s nnp=%s font_h=%d noise=%.4f\\n",
        major, minor, rev, jit.version, uid, nnp, rasterizer:getHeight(), noise
    )
    local ok, err = love.filesystem.write("smoke_output.txt", payload)
    assert(ok, "love.filesystem.write failed: " .. tostring(err))

    local out_path = os.getenv("LOVE_SMOKE_OUT")
    if out_path then
        local f = assert(io.open(out_path, "w"))
        f:write(payload)
        f:close()
    end

    io.write(payload)
    io.flush()
    love.event.quit(0)
end
"""

with zipfile.ZipFile(sys.argv[1], "w", zipfile.ZIP_DEFLATED) as zf:
    zf.writestr("conf.lua", conf_lua)
    zf.writestr("main.lua", main_lua)
PY
chmod 0644 "$work/smoke.love"

home="$work/home"
cache="$work/cache"
out_dir="$work/out"
mkdir -p "$home/.config" "$home/.local/share" "$cache/mesa" "$out_dir"
chown -R 20001:20001 "$home" "$cache" "$out_dir"
chmod 0755 "$home" "$home/.config" "$home/.local/share" "$cache" "$cache/mesa" "$out_dir"

# Execute all LÖVE smoke checks under non-root UID 20001 / GID 20001 + NoNewPrivs=1.
python3 - "$rt1" "$rootfs" "$work/smoke.love" "$home" "$cache" "$out_dir" <<'PY'
import ctypes
import os
from pathlib import Path
import subprocess
import sys

rt1, rootfs, love_game, home, cache, out_dir = sys.argv[1:]
ld_so = f"{rt1}/lib/ld-linux-aarch64.so.1"

libc = ctypes.CDLL("libc.so.6", use_errno=True)
PR_SET_NO_NEW_PRIVS = 38


def drop_privs() -> None:
    os.setgroups([])
    os.setgid(20001)
    os.setuid(20001)
    os.umask(0o007)
    if libc.prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) != 0:
        err = ctypes.get_errno()
        raise OSError(err, os.strerror(err))


def run_love(lib_path: str, binary: str, args: list[str], extra_env: dict[str, str] | None = None) -> str:
    env = {
        "PATH": "/usr/bin:/bin",
        "HOME": home,
        "XDG_CONFIG_HOME": f"{home}/.config",
        "XDG_DATA_HOME": f"{home}/.local/share",
        "XDG_CACHE_HOME": cache,
        "MESA_SHADER_CACHE_DIR": f"{cache}/mesa",
        "__EGL_VENDOR_LIBRARY_DIRS": f"{rt1}/share/glvnd/egl_vendor.d",
        "LIBGL_DRIVERS_PATH": f"{rt1}/lib/dri",
        "GBM_BACKENDS_PATH": f"{rt1}/lib/gbm",
        "ALSA_CONFIG_DIR": f"{rt1}/share/alsa",
        "ALSA_CONFIG_PATH": f"{rt1}/share/alsa/alsa.conf",
        "SDL_VIDEODRIVER": "dummy",
        "SDL_AUDIODRIVER": "dummy",
        "ALSOFT_DRIVERS": "null",
    }
    if extra_env:
        env.update(extra_env)
    cmd = [ld_so, "--library-path", lib_path, binary, *args]
    res = subprocess.run(
        cmd,
        env=env,
        preexec_fn=drop_privs,
        capture_output=True,
        text=True,
        timeout=60,
    )
    if res.returncode != 0:
        sys.stderr.write(f"FAIL cmd={cmd} rc={res.returncode}\nstdout:\n{res.stdout}\nstderr:\n{res.stderr}\n")
        raise SystemExit(1)
    return res.stdout + res.stderr


for bin_rel in ("bin/love", "love", "love.aarch64"):
    ver = run_love(f"{rt1}/lib", f"{rootfs}/{bin_rel}", ["--version"])
    print(f"{bin_rel} --version: {ver.strip()}")
    assert "LOVE 11.5" in ver, f"unexpected version output for {bin_rel}: {ver!r}"

# 1. Headless .love run using Runtime 1 --library-path only ($ORIGIN RUNPATH loads bundled libs).
out_file_1 = Path(out_dir) / "run1.txt"
run1 = run_love(f"{rt1}/lib", f"{rootfs}/bin/love", [love_game], {"LOVE_SMOKE_OUT": str(out_file_1)})
print("=== headless .love run (UID 20001, Runtime 1 + $ORIGIN RUNPATH) ===")
print(run1.strip())
assert "LOVE_SMOKE_OK version=11.5." in run1, run1
assert "uid=20001 nnp=1" in run1, run1
assert out_file_1.is_file() and "LOVE_SMOKE_OK" in out_file_1.read_text(encoding="utf-8")
assert out_file_1.stat().st_uid == 20001

save_file = Path(home) / ".local/share/love/gizlet-love-smoke/smoke_output.txt"
assert save_file.is_file(), f"expected save file {save_file}"
assert "LOVE_SMOKE_OK" in save_file.read_text(encoding="utf-8")
assert save_file.stat().st_uid == 20001

# 2. Headless .love run simulating PortMaster LD_LIBRARY_PATH ($rt1/lib:$rootfs/libs.aarch64).
out_file_2 = Path(out_dir) / "run2.txt"
run2 = run_love(
    f"{rt1}/lib:{rootfs}/libs.aarch64",
    f"{rootfs}/love.aarch64",
    [love_game],
    {"LOVE_SMOKE_OUT": str(out_file_2)},
)
print("=== headless .love run (UID 20001, PortMaster symlink + libs.aarch64) ===")
print(run2.strip())
assert "LOVE_SMOKE_OK version=11.5." in run2, run2
assert out_file_2.is_file() and "LOVE_SMOKE_OK" in out_file_2.read_text(encoding="utf-8")
PY

# Verify love.txt exports expected PortMaster variables cleanly without clobbering Runtime 1.
bash -eu -c '
    DEVICE_ARCH=aarch64
    LD_LIBRARY_PATH="'"$rt1"'/lib"
    source "'"$rootfs"'/love.txt"
    [ "$LOVE_VERSION" = "11.5" ]
    [ "$RUNTIME_DIR" = "'"$rootfs"'" ]
    [ "$LOVE_GPTK" = "love.aarch64" ]
    [ "$LOVE_BINARY" = "'"$rootfs"'/love.aarch64" ]
    case "$LOVE_RUN" in
        "env LD_LIBRARY_PATH='"$rt1"'/lib:'"$rootfs"'/libs.aarch64 '"$rootfs"'/love.aarch64") ;;
        *) echo "unexpected LOVE_RUN: $LOVE_RUN" >&2; exit 1 ;;
    esac
'

echo "smoke_love.sh: all checks passed"
