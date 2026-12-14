#!/usr/bin/env python3
"""Unit tests for Schema 3 LÖVE runtime manifest, .gzl packaging, and notice generation."""

import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest
import zipfile

PROJECT = Path(__file__).resolve().parent.parent


class PackagingTests(unittest.TestCase):
    def test_manifest_omits_entry_and_sets_schema3_mount_names(self) -> None:
        with TemporaryDirectory() as tmp:
            out = Path(tmp) / "manifest.json"
            subprocess.run(
                [sys.executable, str(PROJECT / "scripts/manifest.py"), str(PROJECT / "gizlet.toml"), str(out)],
                check=True,
            )
            manifest = json.loads(out.read_text(encoding="utf-8"))
            self.assertEqual(manifest["schema"], 3)
            self.assertEqual(manifest["kind"], "runtime")
            self.assertEqual(manifest["id"], "io.gizlet.runtime-love")
            self.assertEqual(manifest["runtime"], 1)
            self.assertEqual(manifest["target"], "aarch64-unknown-linux-gnu")
            self.assertEqual(manifest["tier"], "lite")
            self.assertEqual(manifest["rootfs"], "runtime.sqfs")
            self.assertEqual(manifest["mount_names"], ["love_11.5.squashfs", "love_11.4.squashfs"])
            self.assertNotIn("entry", manifest)
            self.assertNotIn("license", manifest)
            self.assertNotIn("links", manifest)

    def test_pack_creates_valid_schema3_gzl_without_entry(self) -> None:
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            stage = root / "stage"
            dist = root / "dist"
            stage.mkdir()
            subprocess.run(
                [sys.executable, str(PROJECT / "scripts/manifest.py"), str(PROJECT / "gizlet.toml"), str(stage / "manifest.json")],
                check=True,
            )
            (stage / "runtime.sqfs").write_bytes(b"hsqs" + b"\x00" * 64)
            (stage / "LICENSE").write_text("MIT\n", encoding="utf-8")
            subprocess.run(
                [sys.executable, str(PROJECT / "scripts/pack.py"), str(stage), str(dist)],
                check=True,
            )
            gzls = list(dist.glob("*.gzl"))
            self.assertEqual(len(gzls), 1)
            with zipfile.ZipFile(gzls[0]) as archive:
                names = set(archive.namelist())
                self.assertIn("manifest.json", names)
                self.assertIn("runtime.sqfs", names)
                self.assertIn("CHECKSUMS", names)
                manifest = json.loads(archive.read("manifest.json"))
                self.assertEqual(manifest["schema"], 3)
                self.assertNotIn("entry", manifest)

    def test_notice_includes_pinned_versions_and_exclusions(self) -> None:
        with TemporaryDirectory() as tmp:
            out = Path(tmp) / "NOTICE.md"
            subprocess.run(
                [sys.executable, str(PROJECT / "scripts/notice.py"), str(PROJECT), "11.5.0-dev.1", str(out)],
                check=True,
            )
            text = out.read_text(encoding="utf-8")
            self.assertIn("11.5", text)
            self.assertIn("1.2.0+dfsg", text)
            self.assertIn("2.32.10", text)
            self.assertIn("20261208T000000Z", text)
            self.assertIn("libluajit-5.1-2", text)
            self.assertIn("libopenal1", text)
            self.assertIn("libfreetype6", text)
            self.assertIn("io.gizlet.runtime-love-11.5.0-dev.1-source.tar", text)

    def test_openal_is_provided_by_runtime1(self) -> None:
        for folder in ("runtime-deps", "runtime1"):
            lock = json.loads((PROJECT / "debian" / folder / "packages.lock.json").read_text())
            packages = {p["name"] for p in lock["packages"]}
            for package in ("libopenal1", "libopenal-data"):
                self.assertEqual(package in packages, folder == "runtime1", package)


if __name__ == "__main__":
    unittest.main()
