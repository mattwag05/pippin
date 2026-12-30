#!/usr/bin/env python3
"""invisible-unicode lint.

Fails when a tracked text file, or its name, holds a character a reviewer
cannot see: zero-width and direction-changing characters, variation selectors,
tag characters and private-use characters. Hidden text like that can carry a
payload or make code read differently from how it runs.

Normal writing passes without an exception list:
  - one emoji variation selector right after a symbol or a keycap base
  - a joiner between two emoji
  - a joiner between two letters of a script that needs it, such as Persian

To put one of the others in a test on purpose, write its escape (`\\u{200B}` in
Swift, `\\u200b` in Python or JSON), not the character.

The scan reads `git ls-files`, so it covers every tracked file, whatever its
extension. Files with a NUL byte count as binary and are skipped.

Usage:
    lint-invisible-unicode.py              # this repo
    lint-invisible-unicode.py --self-test  # built-in cases
"""

from __future__ import annotations

import re
import subprocess
import sys
import tempfile
import unicodedata
from pathlib import Path

HIDDEN = re.compile(
    "["
    "\u00ad\u061c\u115f\u1160\u17b4\u17b5\u180b-\u180f"
    "\u200b-\u200f\u202a-\u202e\u2060-\u206f"
    "\u3164\ufe00-\ufe0f\ufeff\uffa0\ufff9-\ufffb"
    "\ue000-\uf8ff"
    "\U000e0000-\U000e0fff\U000f0000-\U0010ffff"
    "]"
)
EMOJI_STYLE = "\ufe0e\ufe0f"
JOINERS = "\u200c\u200d"


def is_symbol(ch: str) -> bool:
    if ch.isascii():
        return ch in "0123456789#*"  # keycap bases
    return unicodedata.category(ch) in {"So", "Sm", "Sk", "Po", "Pd"}


def is_joining_letter(ch: str) -> bool:
    return ord(ch) > 0x2FF and unicodedata.category(ch)[0] in "LM"


def is_normal(text: str, i: int) -> bool:
    """True for the few hidden characters that ordinary writing needs."""
    ch = text[i]
    before = text[i - 1] if i else ""
    after = text[i + 1] if i + 1 < len(text) else ""
    if ch in EMOJI_STYLE:
        return bool(before) and is_symbol(before)
    if ch in JOINERS and before and after:
        if is_joining_letter(before) and is_joining_letter(after):
            return True
        emoji_before = before in EMOJI_STYLE or (not before.isascii() and is_symbol(before))
        return ch == "\u200d" and emoji_before and not after.isascii() and is_symbol(after)
    return False


def findings(text: str) -> list[tuple[int, str]]:
    """(line, code point) for each hidden character that is out of place."""
    return [
        (text.count("\n", 0, m.start()) + 1, f"U+{ord(m.group()):04X}")
        for m in HIDDEN.finditer(text)
        if not is_normal(text, m.start())
    ]


def scan(root: Path) -> tuple[int, list[str]]:
    listed = subprocess.run(["git", "-C", str(root), "ls-files", "-z"], capture_output=True, check=True).stdout
    scanned, problems = 0, []
    for name in filter(None, listed.decode("utf-8", "surrogateescape").split("\0")):
        for _, code in findings(name):
            problems.append(f"{ascii(name)}: {code} in the file name")
        path = root / name
        if path.is_symlink() or not path.is_file():
            continue
        data = path.read_bytes()
        if b"\0" in data:
            continue
        scanned += 1
        found = findings(data.decode("utf-8", "replace"))
        # One line per place, not per character: a hidden payload is long.
        for line in sorted({line for line, _ in found}):
            codes = [code for at, code in found if at == line]
            more = f" and {len(codes) - 3} more" if len(codes) > 3 else ""
            problems.append(f"{ascii(name)[1:-1]}:{line}: {', '.join(codes[:3])}{more}")
    return scanned, problems


def self_test() -> int:
    cases = [
        ("plain code", "let a = 1", False),
        ("emoji with its style selector", "\u2764\ufe0f and 1\ufe0f\u20e3", False),
        ("joined emoji", "\U0001f469\u200d\U0001f4bb \U0001f3f4\u200d\u2620\ufe0f", False),
        ("joined emoji after a style selector", "\u2764\ufe0f\u200d\U0001f525", False),
        ("Persian non-joiner", "\u0645\u06cc\u200c\u062e\u0648\u0627\u0647\u0645", False),
        ("an escape is not the character", r"\u{200B} \u200b", False),
        ("zero-width space", "pass\u200bword", True),
        ("joiner between Latin letters", "ad\u200dmin", True),
        ("right-to-left override", "a = \u202e1", True),
        ("isolate", "a = \u20661\u2069", True),
        ("selector after a letter", "a\ufe0f", True),
        ("run of selectors after an emoji", "\u2764\ufe0f\ufe01\ufe02", True),
        ("supplementary selectors", "x\U000e0100\U000e0101", True),
        ("tag characters", "x\U000e0041", True),
        ("private use", "x\ue000 y\U000f0000", True),
        ("byte order mark", "\ufeffimport x", True),
    ]
    bad = [name for name, text, wanted in cases if bool(findings(text)) != wanted]

    # The scan itself, on a real repo: a planted character, a clean file, a
    # binary file, an untracked file and a file with an extension of its own.
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        subprocess.run(["git", "init", "-q", tmp], check=True)
        (root / "clean.swift").write_text("let ok = 1\n")
        (root / "blob.bin").write_bytes(b"\0" + "\u200b".encode())
        subprocess.run(["git", "-C", tmp, "add", "."], check=True)
        if scan(root) != (1, []):
            bad.append(f"clean repo: {scan(root)}")
        (root / "run.sh").write_text("echo a\necho b\u200b\n")
        if scan(root) != (1, []):
            bad.append("an untracked file was scanned")
        subprocess.run(["git", "-C", tmp, "add", "."], check=True)
        if scan(root) != (2, ["run.sh:2: U+200B"]):
            bad.append(f"planted character: {scan(root)}")

    for name in bad:
        print(f"self-test FAIL {name}", file=sys.stderr)
    if not bad:
        print(f"invisible-unicode self-test: {len(cases) + 3} cases ok")
    return 1 if bad else 0


def main() -> int:
    if sys.argv[1:] == ["--self-test"]:
        return self_test()
    if sys.argv[1:]:
        print(__doc__, file=sys.stderr)
        return 2
    scanned, problems = scan(Path(__file__).resolve().parent.parent)
    if not scanned:
        print("invisible-unicode lint: no files scanned, so this proves nothing", file=sys.stderr)
        return 1
    for problem in problems:
        print(problem)
    if problems:
        print("invisible-unicode lint: remove these characters, or write their escape in a test.", file=sys.stderr)
        return 1
    print(f"invisible-unicode lint: clean ({scanned} files scanned).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
