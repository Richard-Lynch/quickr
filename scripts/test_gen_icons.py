"""Tests for scripts/gen-icons.py (docs/specs/themes.md §4.3, §7.3 IA).

    python3 -m unittest discover -s scripts -p 'test_*.py'

Each test copies shared/icons.json and shared/icons/ into a temporary root, so the repo is never
written.
"""

from __future__ import annotations

import contextlib
import importlib.util
import io
import json
import shutil
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("gen_icons", HERE / "gen-icons.py")
assert spec and spec.loader
gen = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gen)


class GenIconsTests(unittest.TestCase):
    def setUp(self) -> None:
        self.root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.root)
        (self.root / "shared").mkdir()
        shutil.copy(gen.ROOT / gen.SOURCE, self.root / gen.SOURCE)
        shutil.copytree(gen.ROOT / gen.GLYPHS, self.root / gen.GLYPHS)

    def run_main(self, *argv: str) -> tuple[int, str]:
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            code = gen.main(list(argv), root=self.root)
        return code, err.getvalue()

    def source(self) -> dict:
        return json.loads((self.root / gen.SOURCE).read_text())

    def write_source(self, doc: dict) -> None:
        (self.root / gen.SOURCE).write_text(json.dumps(doc))

    def glyph(self, iid: str) -> Path:
        return self.root / gen.GLYPHS / f"{iid}.svg"

    def test_the_repo_is_fresh(self) -> None:
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            code = gen.main(["--check"])
        self.assertEqual(code, 0, err.getvalue())

    def test_generate_then_check_is_clean_and_a_hand_edit_is_stale(self) -> None:
        self.assertEqual(self.run_main(), (0, ""))
        self.assertEqual(self.run_main("--check"), (0, ""))
        favicon = self.root / gen.FAVICON
        favicon.write_text(favicon.read_text().replace("#294ee0", "#e8590c"))
        code, err = self.run_main("--check")
        self.assertEqual(code, 1)
        self.assertIn(f"{gen.FAVICON} is stale", err)

    def test_an_unregenerated_source_edit_makes_the_swift_list_stale(self) -> None:
        self.run_main()
        doc = self.source()
        doc["icons"][1]["name"] = "Ring"
        self.write_source(doc)
        code, err = self.run_main("--check")
        self.assertEqual(code, 1)
        self.assertIn(f"{gen.SWIFT} is stale", err)

    def test_svg_variants(self) -> None:
        out = self.root / "svg"
        self.assertEqual(self.run_main("--svg", str(out)), (0, ""))
        doc = self.source()
        lines = (out / "icons.txt").read_text().splitlines()
        self.assertEqual(
            [line.split()[0] for line in lines], [i["id"] for i in doc["icons"]]
        )
        self.assertEqual(lines[0], f"{doc['default']} primary")
        light = (out / "tally-light.svg").read_text()
        self.assertIn(
            '<rect id="bg" width="512" height="512" fill="#294ee0"/>', light
        )  # full bleed
        self.assertNotIn("{{", light)
        dark = (out / "tally-dark.svg").read_text()
        self.assertIn('fill="#0f1115"', dark)
        self.assertIn('stroke="#8b9fee"', dark)
        tinted = (out / "tally-tinted.svg").read_text()
        self.assertNotIn('id="bg"', tinted)
        self.assertIn('stroke="#ffffff"', tinted)

    def test_favicon_keeps_the_corners_and_app_mark_uses_current_color(self) -> None:
        self.run_main()
        self.assertIn('rx="116" fill="#294ee0"', (self.root / gen.FAVICON).read_text())
        mark = (self.root / gen.APP_MARK).read_text()
        self.assertIn("currentColor", mark)
        self.assertNotIn("#", mark.split("=", 1)[1])

    def test_the_default_is_the_primary_icon_in_swift(self) -> None:
        self.run_main()
        swift = (self.root / gen.SWIFT).read_text()
        self.assertIn('AppIconInfo(id: "tally", name: "Tally"', swift)
        self.assertIn("alternateName: nil)", swift)
        self.assertIn('alternateName: "AppIcon-ring")', swift)

    def assert_refused(self, message: str) -> None:
        code, err = self.run_main()
        self.assertEqual(code, 2, err)
        self.assertIn(message, err)

    def test_source_validation(self) -> None:
        base = self.source()
        cases = [
            ("unknown key extra", lambda d: d.update(extra=1)),
            ("default 'nope' is not an icon", lambda d: d.update(default="nope")),
            ("duplicate id 'tally'", lambda d: d["icons"][1].update(id="tally")),
            ("must match", lambda d: d["icons"][0].update(id="Tally")),
            ("must match", lambda d: d["icons"][0].update(id="tally\n")),
            (
                "name must be 1 to 24 printable",
                lambda d: d["icons"][0].update(name="T\nally"),
            ),
            (
                "blurb must be 1 to 60 printable",
                lambda d: d["icons"][0].update(blurb="x" * 61),
            ),
            (
                "is not a lowercase #rrggbb colour",
                lambda d: d["icons"][0]["dark"].update(fg="#8B9FEE"),
            ),
            ("missing fg", lambda d: d["icons"][0]["light"].pop("fg")),
            ("icons must be a non-empty list", lambda d: d.update(icons=[])),
        ]
        for message, edit in cases:
            with self.subTest(message):
                doc = json.loads(json.dumps(base))
                edit(doc)
                self.write_source(doc)
                self.assert_refused(message)

    def test_glyph_files_match_the_source(self) -> None:
        shutil.copy(self.glyph("tally"), self.glyph("extra"))
        self.assert_refused("extra.svg is not in shared/icons.json")
        self.glyph("extra").unlink()
        self.glyph("ring").unlink()
        self.assert_refused("no SVG for ring")

    def test_glyph_rules(self) -> None:
        original = self.glyph("tr").read_text()
        cases = [
            (
                "<text> must be outlined",
                original.replace("</svg>", '<text x="0" y="0">t</text>\n</svg>'),
            ),
            ("needs exactly one", original.replace('<rect id="bg"', '<rect id="back"')),
            (
                "uses {{bg}}",
                original.replace("</svg>", '<circle r="4" fill="{{bg}}"/>\n</svg>'),
            ),
            (
                "unknown placeholder accent",
                original.replace("</svg>", '<circle r="4" fill="{{accent}}"/>\n</svg>'),
            ),
            ("never uses {{fg}}", original.replace("{{fg}}", "#ffffff")),
            (
                "mask #m is not defined",
                original.replace("</svg>", '<path d="M0 0" mask="url(#m)"/>\n</svg>'),
            ),
            (
                "mask #m is never used",
                original.replace("</svg>", '<mask id="m"><rect width="9" height="9"/></mask>\n</svg>'),
            ),
        ]
        for message, text in cases:
            with self.subTest(message):
                self.glyph("tr").write_text(text)
                self.assert_refused(message)
        self.glyph("tr").write_text(original)
        self.assertEqual(self.run_main(), (0, ""))


if __name__ == "__main__":
    unittest.main()
