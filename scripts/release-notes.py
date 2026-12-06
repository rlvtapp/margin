#!/usr/bin/env python3
"""The update feed's release notes for one version, in every language Margin has.

Reads that version's entry in Sources/MailUI/Model/Changelog.swift (the same notes as the
What's New sheet) and Apps/Shared/Changelogs/*.lproj/Changelog-<version>.strings, and prints one
Sparkle <description> per language. Sparkle shows the one matching the Mac's language in its
update window. A version without its own entry (a fix the same day, 2026.11.26.1) gets the
newest notes before it, as the What's New sheet does. Prints nothing when there are none.

    scripts/release-notes.py 2026.11.26
"""
import html, json, pathlib, re, subprocess, sys

_SWIFT_ESCAPES = {
    "0": "\0",
    "\\": "\\",
    "t": "\t",
    "n": "\n",
    "r": "\r",
    '"': '"',
    "'": "'",
}


def version_key(v: str):
    """Parse dot-separated version strings safely, including non-numeric suffixes."""
    core, sep, suffix = v.strip().partition("-")
    parts = []
    for part in core.split("."):
        match = re.match(r"^(\d+)(.*)$", part)
        if match:
            parts.append((int(match.group(1)), match.group(2)))
        else:
            parts.append((0, part))
    # Plain releases sort after pre-releases (hyphenated suffixes) with the same numeric core.
    return (parts, 1 if not sep else 0, suffix)


def unescape(text: str) -> str:
    """Unescape a Swift string literal without corrupting UTF-8 characters."""
    def replace(match: re.Match[str]) -> str:
        hex_digits = match.group(1)
        if hex_digits is not None:
            return chr(int(hex_digits, 16))
        ch = match.group(2)
        return _SWIFT_ESCAPES.get(ch, ch)

    return re.sub(r"\\u\{([0-9A-Fa-f]{1,8})\}|\\(.)", replace, text)


def main() -> int:
    if len(sys.argv) < 2:
        print("Usage: scripts/release-notes.py <version>", file=sys.stderr)
        return 2

    root = pathlib.Path(__file__).resolve().parent.parent
    version = sys.argv[1]
    source = (root / "Sources/MailUI/Model/Changelog.swift").read_text(encoding="utf-8")
    # The newest block at or before this version: from its ChangelogRelease(version: "…") to the next.
    blocks = re.split(r'ChangelogRelease\(version:\s*"', source)[1:]
    target = version_key(version)
    block = next((b for b in blocks if version_key(b.split('"', 1)[0]) <= target), None)
    if block is None:
        return 0
    notes_version = block.split('"', 1)[0]
    table = f"Changelog-{notes_version}"
    translations = {
        path.parent.stem: json.loads(subprocess.check_output(
            ["plutil", "-convert", "json", "-o", "-", str(path)], text=True))
        for path in sorted((root / "Apps/Shared/Changelogs").glob(f"*.lproj/{table}.strings"))
    }
    string = r'String\(localized:\s*"((?:[^"\\]|\\.)*)",\s*table:\s*"' + re.escape(table) + r'"\)'
    changes = re.findall(r'title:\s*' + string + r',\s*detail:\s*' + string, block)
    if not changes:
        return 0

    source_language = "en"

    def translated(key: str, language: str) -> str:
        if language == source_language:
            return key
        return translations[language].get(key) or key

    languages = {source_language}
    for title, detail in changes:
        for key in (unescape(title), unescape(detail)):
            languages |= {language for language, strings in translations.items() if key in strings}

    for language in sorted(languages, key=lambda l: (l != source_language, l)):
        rows = "".join(
            f"<li><b>{html.escape(translated(unescape(t), language))}</b><br>"
            f"{html.escape(translated(unescape(d), language))}</li>"
            for t, d in changes
        )
        safe_rows = rows.replace("]]>", "]]]]><![CDATA[>")
        lang = "" if language == source_language else f' xml:lang="{html.escape(language, quote=True)}"'
        print(f'      <description{lang}><![CDATA[<ul>{safe_rows}</ul>]]></description>')
    return 0


if __name__ == "__main__":
    sys.exit(main())
