#!/usr/bin/env python3
"""Validate native translation tables, optionally against compiler extraction.

    python3 scripts/check-localizations.py
    python3 scripts/check-localizations.py --strict-missing --strict-format
    python3 scripts/check-localizations.py --extracted-strings /tmp/margin-loc
"""
import argparse
import json
from pathlib import Path
import re
import subprocess
import sys

# Locales that intentionally inherit most strings from English and only override regional variants.
FALLBACK_LOCALES = {"en-CA"}

# Matches Objective-C / Swift printf-style format specifiers (excluding literal `%%` and space flags
# so prose percentages like `20% de` are never mistaken for format placeholders).
FORMAT_SPECIFIER_RE = re.compile(
    r"%(?:(\d+)\$)?[-+#0]*\d*(?:\.\d+)?(?:hh|h|ll|l|q|L|z|t|j)?([@dDiIuUxXoOfFeEgGcCsSpPaA%])"
)


def extract_format_specifiers(text: str):
    """Return sorted (1-based argument index, length+conversion type) pairs for a string."""
    specs = []
    implicit_index = 1
    for match in FORMAT_SPECIFIER_RE.finditer(text):
        full = match.group(0)
        conv = match.group(2)
        if conv == "%":
            continue
        pos_group = match.group(1)
        if pos_group is not None:
            pos = int(pos_group)
        else:
            pos = implicit_index
            implicit_index += 1
        # Keep length modifier + conversion (e.g. `lld`, `@`, `d`, `f`) so type compatibility is checked.
        type_token = re.sub(r"^%(?:\d+\$)?[-+#0]*\d*(?:\.\d+)?", "", full)
        specs.append((pos, type_token))
    return sorted(specs)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--extracted-strings", type=Path)
    parser.add_argument(
        "--strict-missing",
        action="store_true",
        help="Fail when non-fallback locales are missing keys present in English.",
    )
    parser.add_argument(
        "--strict-format",
        action="store_true",
        help="Fail when localized format specifiers do not match English.",
    )
    parser.add_argument(
        "--strict",
        action="store_true",
        help="Enable both --strict-missing and --strict-format.",
    )
    args = parser.parse_args()
    strict_missing = args.strict or args.strict_missing
    strict_format = args.strict or args.strict_format

    shared = Path(__file__).resolve().parent.parent / "Apps/Shared"
    tables = {}
    errors = []
    warnings = []
    for path in sorted(shared.rglob("*.lproj/*.strings")):
        try:
            values = json.loads(subprocess.check_output(
                ["plutil", "-convert", "json", "-o", "-", str(path)], text=True))
        except subprocess.CalledProcessError:
            errors.append(f"{path}: invalid strings file")
            continue
        localized = tables.setdefault(path.parent.stem, {})
        if path.stem in localized:
            errors.append(f"{path}: duplicate table for {path.parent.stem}")
        localized[path.stem] = values

    source = tables.get("en", {})
    if not source:
        errors.append("Missing English translation tables")

    # A later build may reuse an older release's notes, so table names must use
    # the notes' version rather than whichever build is currently being shipped.
    changelog = (shared.parent.parent / "Sources/MailUI/Model/Changelog.swift").read_text(encoding="utf-8")
    blocks = re.split(r'ChangelogRelease\(version:\s*"', changelog)[1:]
    release_tables = set()
    for block in blocks:
        version = block.split('"', 1)[0]
        table = f"Changelog-{version}"
        release_tables.add(table)
        entries = re.findall(
            r'String\(localized:\s*("(?:[^"\\]|\\.)*"),\s*table:\s*"([^"]+)"\)', block)
        keys = {json.loads(key) for key, _ in entries}
        if not entries or any(actual != table for _, actual in entries):
            errors.append(f"Changelog {version}: titles and descriptions must use {table}")
        if source.get(table, {}).keys() != keys:
            errors.append(f"{table}: English keys differ from the release's titles and descriptions")
    if {table for table in source if table.startswith("Changelog")} != release_tables:
        errors.append("Changelog translation tables differ from the releases in Changelog.swift")

    for locale, localized in sorted(tables.items()):
        if localized.keys() != source.keys():
            errors.append(f"{locale}: table names differ from English")
        missing_count = 0
        for table, values in sorted(localized.items()):
            source_values = source.get(table, {})
            for key in sorted(values.keys() - source_values.keys()):
                errors.append(f"{locale}/{table}: unknown source key {key!r}")
            if locale != "en" and locale not in FALLBACK_LOCALES:
                missing_keys = sorted(source_values.keys() - values.keys())
                missing_count += len(missing_keys)
                if strict_missing and missing_keys:
                    errors.append(
                        f"{locale}/{table}: missing {len(missing_keys)} key(s) from English"
                    )
            if locale != "en":
                for key, localized_value in sorted(values.items()):
                    if key not in source_values:
                        continue
                    expected_specs = extract_format_specifiers(source_values[key])
                    actual_specs = extract_format_specifiers(localized_value)
                    if expected_specs != actual_specs:
                        message = (
                            f"{locale}/{table}: format specifier mismatch for {key!r} "
                            f"(en={expected_specs}, {locale}={actual_specs})"
                        )
                        if strict_format:
                            errors.append(message)
                        else:
                            warnings.append(f"warning: {message}")
        if locale != "en" and locale not in FALLBACK_LOCALES and missing_count and not strict_missing:
            warnings.append(
                f"warning: {locale}: missing {missing_count} key(s) from English "
                f"(pass --strict-missing to fail)"
            )

    # Localizable contains legacy and shared controls; feature tables have explicit
    # lookups, so an extracted key missing from English is an incorrect table move.
    if args.extracted_strings:
        files = list(args.extracted_strings.rglob("*.stringsdata"))
        if not files:
            errors.append(f"{args.extracted_strings}: no compiler extraction files")
        for path in files:
            data = json.loads(path.read_text(encoding="utf-8"))
            for table, entries in data.get("tables", {}).items():
                if table == "Localizable":
                    continue
                for entry in entries:
                    if entry["key"] not in source.get(table, {}):
                        errors.append(f"{data['source']}: missing {table} key {entry['key']!r}")

    if warnings:
        print("\n".join(warnings), file=sys.stderr)
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 1
    print(f"Validated {len(source)} translation tables across {len(tables)} locales.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
