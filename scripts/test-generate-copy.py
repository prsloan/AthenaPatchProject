#!/usr/bin/env python3
"""Tests for scripts/generate-copy.py: what it rejects, what it writes, and when --check fails."""
# SPDX-License-Identifier: GPL-3.0-or-later

import importlib.util
import io
import pathlib
import tempfile
import unittest

_SPEC = importlib.util.spec_from_file_location(
    "generate_copy", pathlib.Path(__file__).resolve().parent / "generate-copy.py"
)
generate_copy = importlib.util.module_from_spec(_SPEC)
_SPEC.loader.exec_module(generate_copy)


class GenerateCopyTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        root = pathlib.Path(self._tmp.name)
        self.locales = root / "locales"
        self.out = root / "Generated"

    def write(self, locale: str, name: str, text: str) -> None:
        directory = self.locales / locale
        directory.mkdir(parents=True, exist_ok=True)
        (directory / name).write_text(text, encoding="utf-8")

    def run_generator(self, check: bool = False):
        out, err = io.StringIO(), io.StringIO()
        code = generate_copy.run(self.locales, self.out, check, out=out, err=err)
        return code, out.getvalue(), err.getvalue()

    def assert_rejected(self, fragment: str) -> None:
        code, _, err = self.run_generator()
        self.assertEqual(code, 1, err)
        self.assertIn(fragment, err)
        self.assertFalse(self.out.exists(), "nothing is generated from an invalid catalog")

    def test_writes_one_swift_file_per_catalog_file_with_typed_arguments(self):
        self.write("en", "app.json", '{"app.title": "Athena \\"Patch\\"", "app.pill.cache": "{active} of {saved}, {active} live"}')
        code, out, err = self.run_generator()
        self.assertEqual(code, 0, err)
        self.assertIn("wrote Copy+app.swift", out)
        swift = (self.out / "Copy+app.swift").read_text(encoding="utf-8")
        self.assertIn('public static let title = CopyText(key: "app.title", english: "Athena \\"Patch\\"")', swift)
        # One argument per distinct placeholder, in the order the text first uses them.
        self.assertIn("public static func cache(active: String, saved: String) -> CopyText {", swift)
        self.assertIn('args: ["active": active, "saved": saved])', swift)
        self.assertIn("public enum pill {", swift)

    def test_escapes_swift_keywords(self):
        self.write("en", "app.json", '{"app.default.in": "In {case}"}')
        self.assertEqual(self.run_generator()[0], 0)
        swift = (self.out / "Copy+app.swift").read_text(encoding="utf-8")
        self.assertIn("public enum `default` {", swift)
        self.assertIn("public static func `in`(`case`: String) -> CopyText {", swift)

    def test_check_fails_until_the_generated_swift_matches(self):
        self.write("en", "app.json", '{"app.title": "One"}')
        code, _, err = self.run_generator(check=True)
        self.assertEqual(code, 1)
        self.assertIn("Copy+app.swift is out of date", err)

        self.assertEqual(self.run_generator()[0], 0)
        self.assertEqual(self.run_generator(check=True)[0], 0)

        self.write("en", "app.json", '{"app.title": "Two"}')
        self.assertEqual(self.run_generator(check=True)[0], 1, "an edit to the JSON makes the Swift stale")

    def test_removes_generated_file_whose_catalog_file_is_gone(self):
        self.write("en", "app.json", '{"app.title": "One"}')
        self.write("en", "old.json", '{"old.title": "Old"}')
        self.assertEqual(self.run_generator()[0], 0)
        (self.locales / "en" / "old.json").unlink()

        code, _, err = self.run_generator(check=True)
        self.assertEqual(code, 1)
        self.assertIn("Copy+old.swift has no matching file", err)
        self.assertEqual(self.run_generator()[0], 0)
        self.assertFalse((self.out / "Copy+old.swift").exists())

    def test_rejects_key_repeated_within_one_file(self):
        self.write("en", "app.json", '{"app.title": "One", "app.title": "Two"}')
        self.assert_rejected("key 'app.title' appears more than once")

    def test_rejects_key_outside_its_file_namespace(self):
        self.write("en", "app.json", '{"other.title": "One"}')
        self.assert_rejected("must start with 'app.'")

    def test_rejects_key_that_is_also_a_prefix(self):
        self.write("en", "app.json", '{"app.pill": "Pill", "app.pill.title": "Title"}')
        self.assert_rejected("'app.pill' cannot be both a key and the prefix of 'app.pill.title'")

    def test_rejects_invalid_json_empty_values_and_bad_keys(self):
        self.write("en", "app.json", '{"app.title": "One",}')
        self.assert_rejected("invalid JSON")
        self.write("en", "app.json", '{"app.title": "  "}')
        self.assert_rejected("must be a non-empty string")
        self.write("en", "app.json", '{"app.2nd": "Two"}')
        self.assert_rejected("invalid key 'app.2nd'")
        self.write("en", "app.json", '{"app.Type": "Kind"}')
        self.assert_rejected("which Swift reserves")
        self.write("en", "app.json", '{"app.title": "Owned by {self}"}')
        self.assert_rejected("placeholder '{self}' in 'app.title' uses a name Swift reserves")

    def test_rejects_translation_with_unknown_key_or_different_placeholders(self):
        self.write("en", "app.json", '{"app.welcome": "Welcome {user}"}')
        self.write("de", "app.json", '{"app.welcome": "Willkommen {name}", "app.extra": "Mehr"}')
        code, _, err = self.run_generator()
        self.assertEqual(code, 1)
        self.assertIn("placeholder mismatch for 'app.welcome'", err)
        self.assertIn("key 'app.extra' does not exist in locales/en", err)

        self.write("de", "app.json", '{"app.welcome": "Willkommen {user}"}')
        self.assertEqual(self.run_generator()[0], 0)
        self.assertEqual([p.name for p in self.out.iterdir()], ["Copy+app.swift"], "only en is generated")


if __name__ == "__main__":
    unittest.main()
