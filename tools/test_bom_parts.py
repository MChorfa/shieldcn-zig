#!/usr/bin/env python3
"""The parts check must fail when the list and the repository disagree.

    python3 tools/test_bom_parts.py
"""
import contextlib
import io
import json
import shutil
import sys
import tempfile
import unittest
from pathlib import Path

sys.dont_write_bytecode = True
import bom_parts

COPIED = [".github", "ci", "zig-pkg", "Dockerfile", "LICENSE", "fonts", "licenses", "apko.yaml", "build.zig.zon", "dagger.json",
          "melange.yaml", "src/icons", "src/render/fonts", "tools"]
CHECKOUT = "actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1"


class PartsCheck(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root, old = Path(tmp.name), (bom_parts.ROOT, bom_parts.LIST)
        for name in COPIED:
            source, target = old[0] / name, self.root / name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copytree(source, target) if source.is_dir() else shutil.copy(source, target)
        bom_parts.ROOT, bom_parts.LIST = self.root, self.root / "tools" / "bom-parts.json"
        self.addCleanup(lambda: (setattr(bom_parts, "ROOT", old[0]), setattr(bom_parts, "LIST", old[1])))

    def add(self, file, text):
        path = self.root / file
        path.write_text(path.read_text() + "\n" + text + "\n")

    def refused(self, says):
        with self.assertRaises(SystemExit) as stop:
            bom_parts.check()
        self.assertIn(says, str(stop.exception))

    def test_the_repository_as_it_is_passes(self):
        with contextlib.redirect_stdout(io.StringIO()):
            bom_parts.check()

    def test_an_action_pinned_to_a_tag_is_refused(self):
        self.add(".github/workflows/oci.yaml", "      - uses: evil/new@v1")
        self.refused("not pinned")

    def test_a_quoted_or_inline_action_is_refused(self):
        for line in (f'      - uses: "{CHECKOUT[:-9]}" # v7.0.1', "      - {uses: evil/new@v1}", '      - "uses": evil/new@v1'):
            with self.subTest(line):
                path = self.root / ".github/workflows/oci.yaml"
                before = path.read_text()
                self.add(".github/workflows/oci.yaml", line)
                self.refused("not pinned")
                path.write_text(before)

    def test_an_action_outside_the_list_is_refused(self):
        self.add(".github/workflows/oci.yaml", f"      - uses: evil/new@{'1' * 40} # v1")
        self.refused("evil/new")

    def test_a_new_pin_in_any_build_file_is_refused(self):
        for file in ("ci/tools.zig", "ci/scripts/install-dagger.sh", "Dockerfile", "dagger.json"):
            with self.subTest(file):
                path = self.root / file
                before = path.read_text()
                self.add(file, "b" * 64)
                self.refused(f"{file} pins {'b' * 64}")
                path.write_text(before)

    def test_changed_vendored_or_generated_files_are_refused(self):
        for file in ("src/render/fonts/inter.zig", "src/icons/embedded.zig"):
            with self.subTest(file):
                path = self.root / file
                before = path.read_text()
                self.add(file, "// changed")
                self.refused(f"{file} has changed")
                path.write_text(before)

    def test_a_shipped_part_without_a_content_check_is_refused(self):
        parts = bom_parts.load()
        for part in parts["parts"]:
            part.pop("unchanged", None)
        bom_parts.LIST.write_text(json.dumps(parts))
        self.refused("nothing ties the list to its content")

    def test_a_shipped_part_without_its_license_text_is_refused(self):
        (self.root / "licenses/zig.txt").unlink()
        self.refused("zig: licenses/zig.txt is not shipped")

    def test_a_license_text_that_is_not_the_vendored_one_is_refused(self):
        self.add("licenses/zigimg.txt", "changed")
        self.refused("zigimg: licenses/zigimg.txt is not the license text")

    def test_a_new_shipped_part_needs_a_license_text(self):
        parts = bom_parts.load()
        parts["parts"][0].pop("notices")
        bom_parts.LIST.write_text(json.dumps(parts))
        self.refused("without its license text")

    def test_what_syft_finds_must_match_the_list(self):
        for name, version in (("evil/new", "v1"), ("actions/checkout", "v6.0.0")):
            with self.subTest(name), self.assertRaises(SystemExit):
                bom_parts.enrich({"components": [{"name": name, "version": version, "purl": f"pkg:github/{name}@{version}"}],
                                  "metadata": {"tools": {"components": []}}})


if __name__ == "__main__":
    unittest.main()
