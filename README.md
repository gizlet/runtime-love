# gizlet/runtime-love

Shared **LÖVE 11.5** (Love2D) ARM64 engine runtime (`io.gizlet.runtime-love`) for Gizlet OS PortMaster ports, built with **Bazel + `@gizlet_os`** as a Schema 3 `kind = "runtime"` package sharing Gizlet OS `Runtime 1`.

This revision requires Runtime 1 from Gizlet OS v0.12.3 or later for OpenAL Soft (`libopenal.so.1`, [Gizlet OS #223](https://github.com/gizlet/os/pull/223)). Runtime 1 also provides `libfreetype.so.6` and `libpng16.so.16`. Update the system runtime before installing this revision on an older card. The ARM64 smoke test loads the shared libraries from the Runtime 1 fixture.

## Layout (`runtime.sqfs`)

Mounted by `io.gizlet.runtime-pm` under `mount_names = ["love_11.5.squashfs", "love_11.4.squashfs"]`:

- `bin/love` — Runtime 1 launcher wrapper invoking `lib/love.bin` through `${GIZLET_RUNTIME_1:-/data/device/runtime/1}/lib/ld-linux-aarch64.so.1` (or `gizlet-run`)
- `love`, `love.aarch64`, `love_11.5`, `love_11.4`, `bin/love.aarch64`, `usr/bin/love` — relative compatibility symlinks to `bin/love`
- `lib/` (with `libs.aarch64 -> lib` symlink) — `love.bin` (LÖVE 11.5 ARM64 ELF with `DT_RUNPATH=$ORIGIN`, GLES preferred via `-DLOVE_GRAPHICS_USE_OPENGLES=1`), `liblove-11.5.so`, and non-Runtime-1 shared libraries from Debian `forky` snapshot `20261208T000000Z` (LuaJIT 2.1, Ogg/Vorbis/Vorbisfile, clean Cairo-free `libtheoradec`, MPG123, ModPlug)
- `love.txt` — PortMaster runtime environment helper
- `usr/share/doc/<pkg>/copyright` — embedded license & copyright notices

## Runtime 1 Contract

`runtime.sqfs` NEVER bundles `libc6`, `ld-linux-aarch64.so.1`, `libstdc++6`, `libgcc_s`, `zlib1g`, Mesa (`libEGL*`, `libGLES*`, `libgbm*`, `libdrm*`, `dri/*`), ALSA (`libasound*`), or `libSDL2*`. All system, graphics, audio, and SDL2 libraries resolve from Gizlet OS `Runtime 1` (`/data/device/runtime/1/lib`).

## Building & Testing

Runs identically on Apple Silicon macOS (via `libkrun`) and Linux ARM64 CI (via user/mount namespaces):

```sh
./scripts/dev.sh test     # syntax checks, packaging unit tests, Bazel build + krun VM smoke test (UID 20001)
./scripts/dev.sh package  # builds dist/io.gizlet.runtime-love-<version>-aarch64-unknown-linux-gnu-lite.gzl
./scripts/dev.sh smoke    # verifies .gzl CHECKSUMS, manifest.json, and runtime.sqfs smoke test
./scripts/dev.sh sources  # writes dist/sources/*-NOTICE.md and *-source.tar
./scripts/ci.sh           # full CI pipeline
```
