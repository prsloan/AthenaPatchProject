#!/usr/bin/env python3
"""Validate the copy catalogs in locales/<lang>/*.json and generate their typed Swift keys.

locales/en/*.json is the only place UI copy is written. This script turns each file into
Sources/AthenaPatchInterface/Localization/Generated/Copy+<file>.swift, where the Swift path is the
JSON key (`Copy.msfs2024.flightTools.title`) and the English text is compiled in as the fallback.
A key whose text has `{placeholders}` becomes a function with one labelled argument per placeholder.

    python3 scripts/generate-copy.py           validate, then rewrite the generated Swift
    python3 scripts/generate-copy.py --check   validate, and fail if the generated Swift is stale

Rules enforced on every locale:
  * a file is one flat JSON object of non-empty strings, with no key repeated;
  * every key in <name>.json starts with `<name>.` and is made of dot-separated identifiers;
  * no key is also the prefix of another key (it could not be both a value and a namespace).
Rules enforced on translations (every locale other than en):
  * each key exists in locales/en and uses the same placeholders.
"""
# SPDX-License-Identifier: GPL-3.0-or-later

import argparse
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
DEFAULT_LOCALES_DIR = ROOT / "locales"
DEFAULT_OUT_DIR = ROOT / "Sources" / "AthenaPatchInterface" / "Localization" / "Generated"
BASE_LOCALE = "en"
GENERATED_PREFIX = "Copy+"

STEM_RE = re.compile(r"^[a-z][a-z0-9]*$")
SEGMENT_RE = re.compile(r"^[a-zA-Z][a-zA-Z0-9]*$")
PLACEHOLDER_RE = re.compile(r"\{([a-zA-Z][a-zA-Z0-9_]*)\}")

# Names Swift will not accept as a member, even in backticks.
FORBIDDEN_IDENTIFIERS = {"self", "Self", "Type", "Protocol", "init", "Any"}
# Names Swift accepts as a member or argument only in backticks.
SWIFT_KEYWORDS = {
    "associatedtype", "class", "deinit", "enum", "extension", "fileprivate", "func", "import",
    "inout", "internal", "let", "open", "operator", "private", "precedencegroup", "protocol",
    "public", "rethrows", "static", "struct", "subscript", "typealias", "var", "break", "case",
    "catch", "continue", "default", "defer", "do", "else", "fallthrough", "for", "guard", "if",
    "in", "repeat", "return", "throw", "switch", "where", "while", "as", "false", "is", "nil",
    "super", "throws", "true", "try",
}


def swift_identifier(name: str) -> str:
    return f"`{name}`" if name in SWIFT_KEYWORDS else name


def swift_string(text: str) -> str:
    escapes = {"\\": "\\\\", '"': '\\"', "\n": "\\n", "\r": "\\r", "\t": "\\t"}
    out = []
    for ch in text:
        if ch in escapes:
            out.append(escapes[ch])
        elif ord(ch) < 0x20 or ch in "\x7f\x85\u2028\u2029":
            out.append("\\u{%X}" % ord(ch))
        else:
            out.append(ch)
    return '"' + "".join(out) + '"'


def placeholders(text: str) -> list[str]:
    """Placeholder names in order of first appearance."""
    seen: list[str] = []
    for name in PLACEHOLDER_RE.findall(text):
        if name not in seen:
            seen.append(name)
    return seen


def load_file(path: pathlib.Path, label: str, errors: list[str]) -> dict[str, str]:
    """Reads one catalog file, reporting every problem in it. Returns its valid entries in file order."""
    repeated: list[str] = []

    def reject_repeats(pairs):
        seen = {}
        for key, value in pairs:
            if key in seen:
                repeated.append(key)
            seen[key] = value
        return seen

    try:
        data = json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=reject_repeats)
    except Exception as exc:
        errors.append(f"{label}: invalid JSON ({exc})")
        return {}
    if not isinstance(data, dict):
        errors.append(f"{label}: root must be a JSON object")
        return {}
    for key in repeated:
        errors.append(f"{label}: key {key!r} appears more than once")

    stem = path.stem
    if not STEM_RE.match(stem):
        errors.append(f"{label}: file name must be a lowercase identifier such as 'common.json'")
        return {}

    entries: dict[str, str] = {}
    for key, value in data.items():
        segments = key.split(".")
        if len(segments) < 2 or not all(SEGMENT_RE.match(s) for s in segments):
            errors.append(f"{label}: invalid key {key!r} (expected dot-separated identifiers)")
            continue
        if segments[0] != stem:
            errors.append(f"{label}: key {key!r} must start with '{stem}.' to match its file name")
            continue
        forbidden = [s for s in segments if s in FORBIDDEN_IDENTIFIERS]
        if forbidden:
            errors.append(f"{label}: key {key!r} uses {forbidden[0]!r}, which Swift reserves")
            continue
        if not isinstance(value, str) or not value.strip():
            errors.append(f"{label}: value for {key!r} must be a non-empty string")
            continue
        forbidden_placeholders = [p for p in placeholders(value) if p in FORBIDDEN_IDENTIFIERS]
        if forbidden_placeholders:
            errors.append(
                f"{label}: placeholder '{{{forbidden_placeholders[0]}}}' in {key!r} uses a name Swift reserves"
            )
            continue
        entries[key] = value

    for key in entries:
        segments = key.split(".")
        for depth in range(2, len(segments)):
            prefix = ".".join(segments[:depth])
            if prefix in entries:
                errors.append(f"{label}: {prefix!r} cannot be both a key and the prefix of {key!r}")
    return entries


def load_locale(locale_dir: pathlib.Path, locales_dir: pathlib.Path, errors: list[str]) -> dict[str, dict[str, str]]:
    """Reads every catalog file of one locale. Returns {file stem: entries}."""
    label = f"{locales_dir.name}/{locale_dir.name}"
    files = sorted(locale_dir.glob("*.json"))
    if not files:
        errors.append(f"{label}: no *.json files found")
    return {path.stem: load_file(path, f"{label}/{path.name}", errors) for path in files}


def render_swift(stem: str, entries: dict[str, str], locales_name: str) -> str:
    tree: dict = {}
    for key, text in entries.items():
        *namespaces, leaf = key.split(".")[1:]
        node = tree
        for name in namespaces:
            node = node.setdefault(name, {})
        node[leaf] = (key, text)

    lines = [
        f"// AthenaPatchInterface -- Typed copy keys for `{locales_name}/{BASE_LOCALE}/{stem}.json`.",
        "// GENERATED by scripts/generate-copy.py. Do not edit: change the JSON, then run the script.",
        "// SPDX-License-Identifier: GPL-3.0-or-later",
        "",
        "extension Copy {",
    ]

    def emit(name: str, node: dict, depth: int) -> None:
        indent = "    " * depth
        lines.append(f"{indent}public enum {swift_identifier(name)} {{")
        previous_was_namespace = None
        for child_name, child in node.items():
            is_namespace = isinstance(child, dict)
            if previous_was_namespace is not None and (is_namespace or previous_was_namespace):
                lines.append("")
            if is_namespace:
                emit(child_name, child, depth + 1)
            else:
                key, text = child
                member = swift_identifier(child_name)
                names = placeholders(text)
                inner = indent + "    "
                if names:
                    params = ", ".join(f"{swift_identifier(n)}: String" for n in names)
                    args = ", ".join(f"{swift_string(n)}: {swift_identifier(n)}" for n in names)
                    lines.append(f"{inner}public static func {member}({params}) -> CopyText {{")
                    lines.append(
                        f"{inner}    CopyText(key: {swift_string(key)}, english: {swift_string(text)}, args: [{args}])"
                    )
                    lines.append(f"{inner}}}")
                else:
                    lines.append(
                        f"{inner}public static let {member} = "
                        f"CopyText(key: {swift_string(key)}, english: {swift_string(text)})"
                    )
            previous_was_namespace = is_namespace
        lines.append(f"{indent}}}")

    emit(stem, tree, 1)
    lines.append("}")
    return "\n".join(lines) + "\n"


def run(locales_dir: pathlib.Path, out_dir: pathlib.Path, check: bool, out=sys.stdout, err=sys.stderr) -> int:
    errors: list[str] = []
    base_dir = locales_dir / BASE_LOCALE
    if not base_dir.is_dir():
        print(f"FAIL: {locales_dir.name}/{BASE_LOCALE}/ default locale directory not found", file=err)
        return 1

    base_files = load_locale(base_dir, locales_dir, errors)
    base = {key: text for entries in base_files.values() for key, text in entries.items()}

    locale_dirs = sorted(d for d in locales_dir.iterdir() if d.is_dir() and not d.name.startswith("."))
    for locale_dir in locale_dirs:
        if locale_dir.name == BASE_LOCALE:
            continue
        label = f"{locales_dir.name}/{locale_dir.name}"
        for entries in load_locale(locale_dir, locales_dir, errors).values():
            for key, text in entries.items():
                if key not in base:
                    errors.append(f"{label}: key {key!r} does not exist in {locales_dir.name}/{BASE_LOCALE}")
                elif set(placeholders(text)) != set(placeholders(base[key])):
                    errors.append(
                        f"{label}: placeholder mismatch for {key!r} "
                        f"(expected {sorted(placeholders(base[key]))}, got {sorted(placeholders(text))})"
                    )

    if errors:
        for message in errors:
            print(f"FAIL: {message}", file=err)
        return 1

    expected = {
        f"{GENERATED_PREFIX}{stem}.swift": render_swift(stem, entries, locales_dir.name)
        for stem, entries in base_files.items()
    }
    existing = {p.name: p for p in out_dir.glob(f"{GENERATED_PREFIX}*.swift")} if out_dir.is_dir() else {}
    stale = sorted(
        name for name, content in expected.items()
        if name not in existing or existing[name].read_text(encoding="utf-8") != content
    )
    orphaned = sorted(set(existing) - set(expected))
    summary = f"{len(base)} copy key(s) in {len(base_files)} file(s) across {len(locale_dirs)} locale(s)"

    if check:
        if stale or orphaned:
            for name in stale:
                print(f"FAIL: {name} is out of date with {locales_dir.name}/{BASE_LOCALE}", file=err)
            for name in orphaned:
                print(f"FAIL: {name} has no matching file in {locales_dir.name}/{BASE_LOCALE}", file=err)
            print("Run: python3 scripts/generate-copy.py", file=err)
            return 1
        print(f"OK: validated {summary}; generated Swift is up to date", file=out)
        return 0

    out_dir.mkdir(parents=True, exist_ok=True)
    for name in stale:
        (out_dir / name).write_text(expected[name], encoding="utf-8")
    for name in orphaned:
        existing[name].unlink()
    changed = [f"wrote {n}" for n in stale] + [f"removed {n}" for n in orphaned]
    print(f"OK: validated {summary}; {', '.join(changed) if changed else 'generated Swift already up to date'}", file=out)
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--check", action="store_true", help="fail instead of writing when the generated Swift is stale")
    parser.add_argument("--locales-dir", type=pathlib.Path, default=DEFAULT_LOCALES_DIR)
    parser.add_argument("--out-dir", type=pathlib.Path, default=DEFAULT_OUT_DIR)
    args = parser.parse_args()
    return run(args.locales_dir, args.out_dir, args.check)


if __name__ == "__main__":
    raise SystemExit(main())
