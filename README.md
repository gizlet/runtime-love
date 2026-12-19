# gizlet/runtime-love

Shared **LÖVE 11.5** (Love2D) ARM64 engine runtime (`io.gizlet.runtime-love`) for Gizlet OS. Apps use it directly as a Schema 3 `runner` (through `bin/launch`). Existing `io.gizlet.runtime-pm` PortMaster ports can still mount it as a shared runtime. It is built with **Bazel + `@gizlet_os`** as a Schema 3 `kind = "runtime"` package on top of Gizlet OS `Runtime 1`.

It requires Runtime 1 from Gizlet OS 0.12.3 or later, which provides OpenAL Soft (`libopenal.so.1`), `libfreetype.so.6` and `libpng16.so.16`. On an older card, update the system runtime before you install this package.

Invariants for contributors: [AGENTS.md](AGENTS.md). Cross-repo runtime contract: [runtimes.md](https://github.com/gizlet/skill/blob/main/skills/gizlet-dev/references/runtimes.md) and [porting.md](https://github.com/gizlet/skill/blob/main/skills/gizlet-dev/references/porting.md).

## Direct Runner Usage

A LÖVE game targets `io.gizlet.runtime-love` directly in `gizlet.toml`. Its `entry` is either a `.love` archive or a game directory (use `"."` when `main.lua` is at the payload root):

```toml
[[packages]]
target = "aarch64-unknown-linux-gnu"
tier = "lite"
runner = "github.com/gizlet/runtime-love"
entry = "game.love"
args = ["--gptk=controls.gptk"] # omit for native gamepad games
```

- **Entry binary**: `bin/launch` is a static `aarch64-unknown-linux-musl` binary. It sits next to `runtime.sqfs` inside the `.gzl`.
- **Runner protocol**: `bin/launch run --dir=<dir> --entry=<relpath> --save=<save_dir> [--gptk=<relpath>] [-- [--gptk=<relpath>] <love_args...>]`. `--gptk` is accepted before `--` and as a leading option after `--`. After `--`, option parsing stops at a second `--` or at the first unrecognized flag. `--entry` and `--gptk` must be relative paths without `..`.
- **Direct ELF execution**: `bin/launch` looks for `lib/love.bin` under `GIZLET_RUNNER_ROOT`, and otherwise next to `/proc/self/exe`. It puts `<runner_root>/lib` first in `LD_LIBRARY_PATH` and starts LÖVE through Runtime 1's `bin/gizlet-run`. If `gizlet-run` is missing, it uses `lib/ld-linux-aarch64.so.1 --library-path <rt1>/lib:<LD_LIBRARY_PATH>` instead. It never goes through the `bin/love` shell wrapper. The Runtime 1 lookup and the environment it sets are described in [AGENTS.md](AGENTS.md).
- **`--gptk=<relpath>`**: starts Runtime 1's `bin/gptokeyb2 love.bin -c <file>`. `<relpath>` is resolved inside `--dir` (or `GIZLET_APP_DIR` when that is separate), and `lib/libinterpose.aarch64.so` is preloaded into `gptokeyb2` only. `bin/launch` forwards `SIGTERM`/`SIGINT`/`SIGHUP` and stops `gptokeyb2` when LÖVE exits. Without `--gptk`, `bin/launch` `exec`s LÖVE directly.
- **Legacy PortMaster compatibility**: `mount_names = ["love_11.5.squashfs", "love_11.4.squashfs"]` stays only for existing `io.gizlet.runtime-pm` ports. `runtime-pm` is frozen, so new ports use the direct runner ([porting guide](https://github.com/gizlet/skill/blob/main/skills/gizlet-dev/references/porting.md)).

## Layout (`runtime.sqfs`)

- `bin/love`: a POSIX launcher wrapper. It runs `lib/love.bin` through `${GIZLET_RUNTIME_1:-/data/device/runtime/1}/lib/ld-linux-aarch64.so.1`, or through `bin/gizlet-run` when the loader is missing. Legacy ports mount the runtime and use this wrapper.
- `love`, `love.aarch64`, `love_11.5`, `love_11.4`, `bin/love.aarch64`, `usr/bin/love`: relative compatibility symlinks to `bin/love`.
- `lib/` (with a `libs.aarch64 -> lib` symlink) contains:
  - `love.bin`: the LÖVE 11.5 ARM64 ELF, with `DT_RUNPATH=$ORIGIN` and GLES preferred via `-DLOVE_GRAPHICS_USE_OPENGLES=1`.
  - `liblove-11.5.so`.
  - The libraries Runtime 1 lacks: LuaJIT 2.1, Ogg/Vorbis/Vorbisfile, MPG123 and ModPlug from the pinned Debian `forky` snapshot, plus a Cairo-free `libtheoradec` built from source.
- `usr/share/luajit-2.1/`: LuaJIT's Lua modules.
- `love.txt`: the PortMaster runtime environment helper.
- `usr/share/doc/<pkg>/copyright`: embedded license and copyright notices.

The Debian snapshot matches gizlet/os `runtime/packages.json`.

## Runtime 1 Contract

`runtime.sqfs` bundles only the libraries that Runtime 1 lacks. glibc, graphics (Mesa/GLVND/DRM), audio (ALSA, OpenAL) and SDL2 all come from Gizlet OS `Runtime 1`. The packaging and smoke scripts reject a forbidden library; the list is in [AGENTS.md](AGENTS.md).

## Building & Testing

The same Bazel build runs on Apple Silicon macOS (through `libkrun`) and in Linux ARM64 CI (`ubuntu-24.04-arm`):

```sh
./scripts/dev.sh build    # Bazel build of bin/launch and LÖVE
./scripts/dev.sh test     # syntax checks, packaging & Rust unit tests, Bazel build + krun VM smoke test (UID 20001)
./scripts/dev.sh package  # builds dist/io.gizlet.runtime-love-<version>-aarch64-unknown-linux-gnu-lite.gzl
./scripts/dev.sh smoke    # verifies .gzl CHECKSUMS, manifest.json, and runtime.sqfs smoke test
./scripts/dev.sh sources  # writes dist/sources/*-NOTICE.md and *-source.tar
./scripts/ci.sh           # full CI pipeline
```
