"""Tests for scripts/gen-themes.py (docs/specs/themes.md §7.3, T0).

    python3 -m unittest discover -s scripts -p 'test_*.py'

Each test copies the generator's two inputs (shared/themes.json and frontend/src/index.css) into a
temporary root, so the repo is never written.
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
spec = importlib.util.spec_from_file_location("gen_themes", HERE / "gen-themes.py")
assert spec and spec.loader
gen = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gen)


class GenThemesTests(unittest.TestCase):
    def setUp(self) -> None:
        self.root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.root)
        for path in (gen.SOURCE, gen.INDEX_CSS):
            (self.root / path).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(gen.ROOT / path, self.root / path)

    def run_main(self, *argv: str) -> tuple[int, str]:
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            code = gen.main(list(argv), root=self.root)
        return code, err.getvalue()

    def source(self) -> dict:
        return json.loads((self.root / gen.SOURCE).read_text())

    def write_source(self, doc: dict) -> None:
        (self.root / gen.SOURCE).write_text(json.dumps(doc))

    def test_the_repo_is_fresh(self) -> None:
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            code = gen.main(["--check"])
        self.assertEqual(code, 0, err.getvalue())

    def test_generate_then_check_is_clean(self) -> None:
        self.assertEqual(self.run_main(), (0, ""))
        self.assertEqual(self.run_main("--check"), (0, ""))

    def test_check_names_a_hand_edited_output(self) -> None:
        self.run_main()
        css = self.root / gen.CSS
        css.write_text(css.read_text().replace("#294ee0", "#294ee1", 1))
        code, err = self.run_main("--check")
        self.assertEqual(code, 1)
        self.assertIn(f"{gen.CSS} is stale", err)

    def test_check_names_outputs_after_an_unregenerated_valid_edit(self) -> None:
        self.run_main()
        doc = self.source()
        doc["themes"][0]["light"]["accent"] = "#2a4ee0"
        self.write_source(doc)
        code, err = self.run_main("--check")
        self.assertEqual(code, 1)
        for path in (
            gen.FIXTURE,
            gen.CSS,
            gen.TS,
            f"{gen.CATALOG}/cobalt/accent.colorset/Contents.json",
        ):
            self.assertIn(f"{path} is stale", err)

    def test_an_invalid_edit_fails_validation_not_freshness(self) -> None:
        self.run_main()
        doc = self.source()
        doc["themes"][0]["light"]["accent"] = "#294EE0"
        self.write_source(doc)
        code, err = self.run_main("--check")
        self.assertEqual(code, 2)
        self.assertIn("is not a lowercase #rrggbb colour", err)
        self.assertNotIn("stale", err)

    def test_removing_a_theme_removes_its_catalogue_folder(self) -> None:
        self.run_main()
        doc = self.source()
        removed = doc["themes"].pop()
        doc["retired"] = {removed["id"]: doc["default"]}
        self.write_source(doc)
        code, err = self.run_main("--check")
        self.assertEqual(code, 1)
        self.assertIn(f"{gen.CATALOG}/{removed['id']}/Contents.json is stale", err)
        self.assertEqual(self.run_main(), (0, ""))
        self.assertFalse((self.root / gen.CATALOG / removed["id"]).exists())
        self.assertIn(f"'{removed['id']}': 'cobalt'", (self.root / gen.TS).read_text())

    def assert_refused(self, doc: dict, message: str) -> None:
        self.write_source(doc)
        code, err = self.run_main()
        self.assertEqual(code, 2)
        self.assertIn(message, err)

    def test_validation(self) -> None:
        base = self.source()
        cases: list[tuple[str, str]] = []

        def case(message: str, edit) -> None:
            doc = json.loads(json.dumps(base))
            edit(doc)
            cases.append((json.dumps(doc), message))

        case("unknown key extra", lambda d: d.update(extra=1))
        case("missing retired", lambda d: d.pop("retired"))
        case("version must be 1", lambda d: d.update(version=2))
        case("default 'nope' is not a theme", lambda d: d.update(default="nope"))
        case("duplicate id 'cobalt'", lambda d: d["themes"][1].update(id="cobalt"))
        case("must match", lambda d: d["themes"][0].update(id="Cobalt"))
        case("name must be 1 to 16 printable", lambda d: d["themes"][0].update(name="x" * 17))
        case("blurb must be 1 to 60 printable", lambda d: d["themes"][0].update(blurb=""))
        case("missing soft", lambda d: d["themes"][0]["dark"].pop("soft"))
        case(
            "unknown key accent",
            lambda d: d["themes"][0]["dark"].update(overrides={"accent": "#000000"}),
        )
        case(
            "retired id 'cobalt' is still a theme",
            lambda d: d.update(retired={"cobalt": "pine"}),
        )
        case("points at 'gone'", lambda d: d.update(retired={"old": "gone"}))
        case("themes must be a non-empty list", lambda d: d.update(themes=[]))
        case("must match", lambda d: d["themes"][0].update(id="pine\n"))
        case("is not a lowercase #rrggbb colour", lambda d: d["themes"][0]["light"].update(paper="#eef0f3\n"))
        case("name must be 1 to 16 printable", lambda d: d["themes"][0].update(name="Co\nbalt"))
        case("blurb must be 1 to 60 printable", lambda d: d["themes"][0].update(blurb="Blue\u0007"))
        case("retired id 'old\\n' must match", lambda d: d.update(retired={"old\n": "cobalt"}))
        for text, message in cases:
            with self.subTest(message):
                self.assert_refused(json.loads(text), message)

    def test_contrast_failures_name_theme_mode_pair_and_ratio(self) -> None:
        doc = self.source()
        doc["themes"][0]["light"]["muted"] = "#a0a4ad"
        self.write_source(doc)
        code, err = self.run_main()
        self.assertEqual(code, 2)
        self.assertRegex(
            err, r"cobalt light: muted on paper is \d\.\d\d:1 \(needs 4\.5\)"
        )

    def test_overrides_replace_a_derived_token(self) -> None:
        doc = self.source()
        doc["themes"][0]["light"]["overrides"] = {"sunken": "#e0e2e6"}
        self.write_source(doc)
        self.assertEqual(self.run_main(), (0, ""))
        fixture = json.loads((self.root / gen.FIXTURE).read_text())
        self.assertEqual(fixture["themes"][0]["light"]["sunken"], "#e0e2e6")

    def test_derived_tokens_reproduce_todays_palette(self) -> None:
        gen.self_check()  # raises when a formula drifts past the tolerance
        self.assertEqual(gen.mix("#000000", "#ffffff", 0.5), "#808080")

    def test_contrast_matches_wcag(self) -> None:
        self.assertAlmostEqual(gen.contrast("#000000", "#ffffff"), 21.0, places=3)
        self.assertAlmostEqual(gen.contrast("#777777", "#ffffff"), 4.48, places=2)


if __name__ == "__main__":
    unittest.main()
