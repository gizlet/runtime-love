#!/usr/bin/env python3
"""Writes NOTICE.md for io.gizlet.runtime-love from gizlet.toml, engine/upstream.bzl, and Debian locks."""

import json
import re
import sys
import tomllib
from pathlib import Path


def parse_upstream(path: Path) -> dict[str, str]:
    text = path.read_text(encoding="utf-8")
    out: dict[str, str] = {}
    for key in (
        "LOVE_VERSION",
        "LOVE_ARCHIVE",
        "LOVE_SHA256",
        "THEORA_VERSION",
        "THEORA_ARCHIVE",
        "THEORA_SHA256",
        "SDL2_VERSION",
        "SDL2_ARCHIVE",
        "SDL2_SHA256",
    ):
        match = re.search(rf'^{key}\s*=\s*"([^"]+)"', text, re.M)
        if not match:
            raise ValueError(f"{path}: missing {key}")
        out[key] = match.group(1)
    for url_key, archive_key in (
        ("LOVE_URL", "LOVE_ARCHIVE"),
        ("THEORA_URL", "THEORA_ARCHIVE"),
        ("SDL2_URL", "SDL2_ARCHIVE"),
    ):
        match = re.search(rf'^{url_key}\s*=\s*"([^"]+)"\s*\+\s*{archive_key}\b', text, re.M)
        if not match:
            raise ValueError(f"{path}: missing {url_key}")
        out[url_key] = match.group(1) + out[archive_key]
    return out


def main() -> None:
    if len(sys.argv) != 4:
        sys.exit(f"usage: {sys.argv[0]} PROJECT_DIR VERSION OUTPUT_MD")

    project = Path(sys.argv[1]).resolve()
    version = sys.argv[2]
    output = Path(sys.argv[3])

    spec = tomllib.loads((project / "gizlet.toml").read_text(encoding="utf-8"))
    up = parse_upstream(project / "engine/upstream.bzl")
    build_lock = json.loads((project / "debian/forky-build/packages.lock.json").read_text(encoding="utf-8"))
    deps_lock = json.loads((project / "debian/runtime-deps/packages.lock.json").read_text(encoding="utf-8"))
    rt1_lock = json.loads((project / "debian/runtime1/packages.lock.json").read_text(encoding="utf-8"))

    pkg = spec["packages"][0]
    mount_names = ", ".join(f"`{name}`" for name in pkg.get("mount_names", []))
    release = f"https://github.com/gizlet/runtime-love/releases/tag/v{version}"

    lines = [
        f"# {spec['name']} ({spec['id']}) {version}: notices",
        "",
        f"This package provides the Gizlet Schema 3 engine runtime `{spec['id']}`",
        f"(mount aliases: {mount_names}), compiled for `aarch64-unknown-linux-gnu` inside",
        f"Debian `{build_lock['suite']}` snapshot `{build_lock['snapshot']}`",
        f"(`https://snapshot.debian.org/archive/debian/{build_lock['snapshot']}/`).",
        "",
        "## Runtime 1 alignment & excluded libraries",
        "",
        "Runtime 1 supplies `libopenal1`, `libopenal-data`, `libfreetype6`, `libpng16-16t64`, `libbrotli1`, `libbz2-1.0`.",
        "",
        "`runtime.sqfs` ships `bin/love`, `lib/liblove-11.5.so`, non-Runtime-1 shared",
        "libraries listed below, PortMaster compatibility symlinks, and copyright notices.",
        "It excludes `libc6`, `ld-linux-aarch64.so.1`, `libstdc++6`, `libgcc_s`, `zlib1g`,",
        "Mesa (`libEGL*`, `libGLES*`, `libgbm*`, `libdrm*`, `dri/*`), ALSA (`libasound*`),",
        "`libudev1`, `libwayland-client0`, and `libSDL2*`, reusing Gizlet OS `Runtime 1`",
        "at run time. Full license texts for every bundled component are embedded inside",
        "`runtime.sqfs` under `/usr/share/doc/<package>/copyright`.",
        "",
        "## Upstream compiled components",
        "",
        f"- **LÖVE (Love2D)** (`{up['LOVE_VERSION']}`): zlib/libpng License",
        f"  - Source: `{up['LOVE_URL']}`",
        f"  - SHA-256: `{up['LOVE_SHA256']}`",
        f"- **libtheora (libtheoradec)** (`{up['THEORA_VERSION']}`, built with `--disable-telemetry`): BSD-3-Clause License",
        f"  - Source: `{up['THEORA_URL']}`",
        f"  - SHA-256: `{up['THEORA_SHA256']}`",
        f"- **SDL2 ABI headers** (`{up['SDL2_VERSION']}`): zlib License (dynamically links Runtime 1 `libSDL2-2.0.so.0`)",
        f"  - Source: `{up['SDL2_URL']}`",
        f"  - SHA-256: `{up['SDL2_SHA256']}`",
        "- **Gizlet packaging & Bazel rules**: MIT License (`https://github.com/gizlet/runtime-love`)",
        "",
        "## Bundled Debian `forky` runtime packages (corresponding sources included in `-source.tar`)",
        "",
        "| Package | Version |",
        "| --- | --- |",
    ]
    for p in deps_lock["packages"]:
        lines.append(f"| {p['name']} | {p['version']} |")

    lines += [
        "",
        "## Corresponding source",
        "",
        f"The complete corresponding source archive is attached to {release} as",
        f"`{spec['id']}-{version}-source.tar`, containing the pinned upstream source",
        "tarballs (`love`, `libtheora`, `SDL2`), the pinned Debian source packages for",
        "every bundled runtime library listed above (including LGPL/GPL components such as",
        "`mpg123`), and this repository's Bazel rules,",
        "lockfiles, and build scripts.",
        "",
        "## Runtime 1 ABI baseline packages (not bundled in `runtime.sqfs`)",
        "",
        "| Package | Version |",
        "| --- | --- |",
    ]
    for p in rt1_lock["packages"]:
        if p["name"] in (
            "libc6",
            "libasound2t64",
            "libdrm2",
            "libegl1",
            "libegl-mesa0",
            "libgbm1",
            "libgcc-s1",
            "libgles2",
            "libstdc++6",
            "libfreetype6",
            "libopenal1",
            "libopenal-data",
            "libpng16-16t64",
            "libbrotli1",
            "libbz2-1.0",
            "libwayland-client0",
            "zlib1g",
        ):
            lines.append(f"| {p['name']} | {p['version']} |")

    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text("\n".join(lines) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
