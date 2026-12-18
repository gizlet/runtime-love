#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
project=$PWD
dist=${GIZLET_DIST:-"$project/dist"}
if [ -z "${PYTHON:-}" ]; then
    for cand in python3 python3.14 python3.13 python3.12 python3.11 /opt/homebrew/bin/python3 /usr/local/bin/python3; do
        if command -v "$cand" >/dev/null 2>&1 && "$cand" -c 'import sys; raise SystemExit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
            python=$cand
            break
        fi
    done
    [ -n "${python:-}" ] || { echo "Python 3.11 or newer is required." >&2; exit 1; }
else
    python=$PYTHON
fi
target=aarch64-unknown-linux-gnu

bazel_cmd() {
    if [ -n "${BAZEL_JOBS:-}" ]; then
        bazel "$@" --jobs="$BAZEL_JOBS"
    else
        bazel "$@"
    fi
}

case ${1:-} in
    build)
        bazel_cmd build //engine:launch //engine:love
        ;;
    test)
        sh -n engine/build_love.sh engine/package_love.sh engine/smoke_love.sh \
            bazel/build_sysroot.sh bazel/build_sdl2.sh bazel/build_runtime1_fixture.sh \
            scripts/dev.sh scripts/ci.sh
        "$python" -m py_compile scripts/manifest.py scripts/pack.py scripts/notice.py scripts/sources.py scripts/update_lock.py scripts/test_packaging.py
        "$python" scripts/test_packaging.py
        bazel_cmd test --test_output=errors //engine:launch_unit_test //engine:love_smoke_test
        bazel_cmd build //engine:launch //engine:runtime
        ;;
    package)
        if [ "$#" -gt 2 ] || [ "${2:-$target}" != "$target" ]; then
            echo "This project packages $target." >&2
            exit 2
        fi
        bazel_cmd build //engine:launch //engine:runtime
        mkdir -p "$dist"
        staging=$(mktemp -d)
        trap 'rm -rf "$staging"' EXIT
        mkdir -p "$staging/bin" "$staging/licenses"
        install -m 0755 bazel-bin/engine/launch "$staging/bin/launch"
        install -m 0644 bazel-bin/engine/runtime.sqfs "$staging/runtime.sqfs"
        install -m 0644 LICENSE "$staging/LICENSE"
        install -m 0644 LICENSE "$staging/licenses/runtime-love-MIT.txt"
        "$python" scripts/manifest.py gizlet.toml "$staging/manifest.json"
        version=$("$python" -c 'import json, sys; print(json.load(open(sys.argv[1]))["version"])' "$staging/manifest.json")
        "$python" scripts/notice.py "$project" "$version" "$staging/NOTICE.md"
        "$python" scripts/pack.py "$staging" "$dist"
        ;;
    smoke)
        gzl=$(ls -t "$dist"/io.gizlet.runtime-love-*-"$target"-lite.gzl 2>/dev/null | head -n 1 || true)
        [ -n "$gzl" ] || { echo "No .gzl package found in $dist; run '$0 package' first." >&2; exit 2; }
        work=$(mktemp -d)
        trap 'rm -rf "$work"' EXIT
        "$python" -I -m zipfile -e "$gzl" "$work/pkg"
        if command -v sha256sum >/dev/null 2>&1; then
            (cd "$work/pkg" && sha256sum --quiet -c CHECKSUMS)
        else
            (cd "$work/pkg" && shasum -a 256 -c CHECKSUMS >/dev/null)
        fi
        cmp -s "$work/pkg/runtime.sqfs" "$project/bazel-bin/engine/runtime.sqfs" || {
            echo "Packaged runtime.sqfs differs from bazel-bin/engine/runtime.sqfs" >&2
            exit 1
        }
        cmp -s "$work/pkg/bin/launch" "$project/bazel-bin/engine/launch" || {
            echo "Packaged bin/launch differs from bazel-bin/engine/launch" >&2
            exit 1
        }
        "$python" - "$work/pkg/manifest.json" "$project/gizlet.toml" <<'PY'
import json, sys, tomllib
m = json.loads(open(sys.argv[1]).read())
t = tomllib.loads(open(sys.argv[2]).read())
pkg = t["packages"][0]
assert m["schema"] == 3, m
assert m["kind"] == "runtime", m
assert m["id"] == t["id"] == "io.gizlet.runtime-love", m
assert m["name"] == t["name"], m
assert m["version"] == t["version"], m
assert m["runtime"] == t.get("runtime", 1) == 1, m
assert m["target"] == pkg["target"], m
assert m["tier"] == pkg["tier"], m
assert m["entry"] == pkg["entry"] == "bin/launch", m
assert m["rootfs"] == pkg["rootfs"] == "runtime.sqfs", m
assert m["mount_names"] == pkg["mount_names"] == ["love_11.5.squashfs", "love_11.4.squashfs"], m
assert "runtimes" not in m, m
PY
        bazel_cmd test --test_output=errors //engine:love_smoke_test
        echo "Smoke verification passed for $gzl"
        ;;
    sources)
        "$python" scripts/sources.py
        ;;
    run)
        echo "Usage: bin/launch run --dir=<dir> --entry=<relpath> --save=<save_dir> [-- [--gptk=<relpath.gptk>] <love_args...>]" >&2
        echo "On Gizlet OS, reference runner = \"github.com/gizlet/runtime-love\" directly in gizlet.toml (or mount via mount_names from io.gizlet.runtime-pm)." >&2
        exit 2
        ;;
    *)
        echo "Usage: $0 build|test|package [TARGET]|smoke|sources|run" >&2
        exit 2
        ;;
esac
