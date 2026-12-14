#!/bin/bash
# Smoke verification for runtime.sqfs inside the forky VM/namespace:
#   1. Unpacks runtime.sqfs and asserts zero duplicate libc6 / Mesa / ALSA / SDL2.
#   2. Verifies bin/love wrapper, lib/love.bin, PortMaster symlinks, bundled libs, and notices.
#   3. Unpacks Runtime 1 fixture and performs full eager symbol relocation checking
#      (LD_TRACE_LOADED_OBJECTS=1 LD_WARN=1 LD_BIND_NOW=1) for lib/love.bin and
#      every bundled shared library against the Runtime 1 fixture.
#   4. Executes the shipped launch paths (bin/love, love, love.aarch64, and love.txt
#      $LOVE_RUN) directly with GIZLET_RUNTIME_1 and LD_BIND_NOW=1 under non-root
#      UID 20001 / GID 20001 + NoNewPrivs=1, confirming /proc/self/maps loads the
#      Runtime 1 loader/libc/SDL2 and running a headless .love game writing output.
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
    -name 'libopenal.so*' -o -name 'libpng16.so*' -o -name 'libfreetype.so*' -o \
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

# Full eager symbol relocation check (equivalent to `ldd -d -r` using Runtime 1's loader).
check_relocations() {
    local lib_path=$1
    local elf=$2
    local out
    out=$(LD_TRACE_LOADED_OBJECTS=1 LD_WARN=1 LD_BIND_NOW=1 \
        "$rt1/lib/ld-linux-aarch64.so.1" --library-path "$lib_path" "$elf" 2>&1) || {
        echo "FAIL: relocation check exited non-zero for $elf:" >&2
        echo "$out" >&2
        exit 1
    }
    if printf '%s\n' "$out" | grep -qiE 'not found|undefined symbol'; then
        echo "FAIL: unresolved dependencies or symbol relocations in $elf:" >&2
        echo "$out" >&2
        exit 1
    fi
    local leaked
    leaked=$(printf '%s\n' "$out" | awk '/=> \// {print $3}' | grep -Ev "^($rt1/lib/|$rootfs/lib/)" || true)
    if [ -n "$leaked" ]; then
        echo "FAIL: $elf resolved libraries outside Runtime 1 and runtime.sqfs/lib:" >&2
        echo "$leaked" >&2
        exit 1
    fi
    printf '%s\n' "$out"
}

echo "=== lib/love.bin eager relocation check (Runtime 1 + \$ORIGIN RUNPATH) ==="
ld_out=$(check_relocations "$rt1/lib" "$rootfs/lib/love.bin")
echo "$ld_out"
for rt1_lib in libSDL2-2.0.so.0 libc.so.6 libstdc++.so.6 libz.so.1 libfreetype.so.6 libpng16.so.16 libopenal.so.1; do
    if ! printf '%s\n' "$ld_out" | grep -Fq "$rt1_lib => $rt1/lib/$rt1_lib"; then
        echo "FAIL: expected $rt1_lib to resolve from Runtime 1 ($rt1/lib/$rt1_lib)" >&2
        exit 1
    fi
done

echo "=== Checking eager symbol relocations for every bundled ELF ==="
for elf in "$rootfs/lib/love.bin" "$rootfs"/lib/*.so*; do
    [ -f "$elf" ] && [ ! -L "$elf" ] || continue
    check_relocations "$rt1/lib:$rootfs/lib" "$elf" >/dev/null
    echo "  OK: ${elf#"$rootfs"/}"
done

# Build a minimal headless .love archive (t.modules.window = false) exercising LuaJIT,
# OpenAL Soft, FreeType2, love.filesystem, love.data, love.math, love.physics, and
# verifying /proc/self/maps loaded Runtime 1's loader, libc, and SDL2.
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

    local rt1 = assert(os.getenv("GIZLET_RUNTIME_1"), "GIZLET_RUNTIME_1 must be set")
    local maps_file = assert(io.open("/proc/self/maps", "r"))
    local maps = maps_file:read("*a")
    maps_file:close()
    for _, lib in ipairs({"ld-linux-aarch64.so.1", "libc.so.6", "libSDL2-2.0.so.0"}) do
        local needle = rt1 .. "/lib/" .. lib
        assert(maps:find(needle, 1, true), "expected Runtime 1 mapping " .. needle)
    end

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

# Execute the shipped launch paths directly (NO manual ld.so invocation) with
# GIZLET_RUNTIME_1 and LD_BIND_NOW=1 under non-root UID 20001 + NoNewPrivs=1.
python3 - "$rt1" "$rootfs" "$work/smoke.love" "$home" "$cache" "$out_dir" <<'PY'
import ctypes
import os
from pathlib import Path
import subprocess
import sys

rt1, rootfs, love_game, home, cache, out_dir = sys.argv[1:]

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


def base_env(extra_env: dict[str, str] | None = None) -> dict[str, str]:
    env = {
        "PATH": "/usr/bin:/bin",
        "GIZLET_RUNTIME_1": rt1,
        "LD_BIND_NOW": "1",
        "HOME": home,
        "XDG_CONFIG_HOME": f"{home}/.config",
        "XDG_DATA_HOME": f"{home}/.local/share",
        "XDG_CACHE_HOME": cache,
        "MESA_SHADER_CACHE_DIR": f"{cache}/mesa",
        "SDL_VIDEODRIVER": "dummy",
        "SDL_AUDIODRIVER": "dummy",
        "ALSOFT_DRIVERS": "null",
    }
    if extra_env:
        env.update(extra_env)
    return env


def run_unpriv(cmd: list[str], extra_env: dict[str, str] | None = None) -> str:
    res = subprocess.run(
        cmd,
        env=base_env(extra_env),
        preexec_fn=drop_privs,
        capture_output=True,
        text=True,
        timeout=60,
    )
    if res.returncode != 0:
        sys.stderr.write(f"FAIL cmd={cmd} rc={res.returncode}\nstdout:\n{res.stdout}\nstderr:\n{res.stderr}\n")
        raise SystemExit(1)
    return res.stdout + res.stderr


for bin_rel in ("bin/love", "love", "love.aarch64", "love_11.5", "love_11.4", "usr/bin/love"):
    ver = run_unpriv([f"{rootfs}/{bin_rel}", "--version"])
    print(f"{bin_rel} --version: {ver.strip()}")
    assert "LOVE 11.5" in ver, f"unexpected version output for {bin_rel}: {ver!r}"

# 1. Headless .love run via shipped bin/love wrapper with LD_BIND_NOW=1 under UID 20001.
out_file_1 = Path(out_dir) / "run1.txt"
run1 = run_unpriv([f"{rootfs}/bin/love", love_game], {"LOVE_SMOKE_OUT": str(out_file_1)})
print("=== headless .love run (UID 20001, shipped bin/love wrapper, LD_BIND_NOW=1) ===")
print(run1.strip())
assert "LOVE_SMOKE_OK version=11.5." in run1, run1
assert "uid=20001 nnp=1" in run1, run1
assert out_file_1.is_file() and "LOVE_SMOKE_OK" in out_file_1.read_text(encoding="utf-8")
assert out_file_1.stat().st_uid == 20001

save_file = Path(home) / ".local/share/love/gizlet-love-smoke/smoke_output.txt"
assert save_file.is_file(), f"expected save file {save_file}"
assert "LOVE_SMOKE_OK" in save_file.read_text(encoding="utf-8")
assert save_file.stat().st_uid == 20001

# 2. Headless .love run via shipped PortMaster love.txt ($LOVE_RUN) under UID 20001.
out_file_2 = Path(out_dir) / "run2.txt"
run2 = run_unpriv(
    [
        "bash",
        "-eu",
        "-c",
        'DEVICE_ARCH=aarch64; source "$1/love.txt"; '
        '[ "$LOVE_VERSION" = "11.5" ]; '
        '[ "$RUNTIME_DIR" = "$1" ]; '
        '[ "$LOVE_GPTK" = "love.aarch64" ]; '
        '[ "$LOVE_BINARY" = "$1/love.aarch64" ]; '
        'exec $LOVE_RUN "$2"',
        "_",
        rootfs,
        love_game,
    ],
    {"LOVE_SMOKE_OUT": str(out_file_2)},
)
print("=== headless .love run (UID 20001, shipped love.txt $LOVE_RUN, LD_BIND_NOW=1) ===")
print(run2.strip())
assert "LOVE_SMOKE_OK version=11.5." in run2, run2
assert out_file_2.is_file() and "LOVE_SMOKE_OK" in out_file_2.read_text(encoding="utf-8")
assert out_file_2.stat().st_uid == 20001
PY

echo "smoke_love.sh: all checks passed"
