#!/usr/bin/env python3
"""version-sync check.

pippin/Version.swift is the single source of truth for the version. A release
bumps it, the CHANGELOG, the tag and the Homebrew tap, but nothing used to make
the README, the skill files or the extension manifest follow, so they went
stale (README still said 2.0.0 after 2.1.1 shipped). This check fails when:

  - SKILL.md files (repo root and docs/skills/*/) carry a frontmatter
    `version:` that differs from Version.swift.
  - README.md's "What's new in X" heading names neither the full version nor
    its MAJOR.MINOR.
  - mcpb/manifest.json (and any plugin.json / marketplace.json in the repo)
    has a `version` that is neither the 0.0.0 placeholder nor Version.swift.
    scripts/build-mcpb.sh stamps the real version at pack time.
  - CHANGELOG.md's newest `## [X.Y.Z]` section or its `[Unreleased]` compare
    link base is not Version.swift.

Historical mentions (older CHANGELOG sections, archive docs, "since v2.0.0"
prose) are deliberately not checked.

Usage: scripts/check-version-sync.py [--self-test] [repo-root]
"""

import json
import re
import sys
import tempfile
from pathlib import Path

PLACEHOLDER = "0.0.0"
SKIP_DIRS = {".git", ".build", "graphify-out", "archive", "node_modules", ".claude", ".review"}


def canonical_version(root):
    text = (root / "pippin" / "Version.swift").read_text()
    m = re.search(r'static let version\s*=\s*"([^"]+)"', text)
    if not m:
        raise SystemExit("check-version-sync: no version constant in pippin/Version.swift")
    return m.group(1)


def frontmatter_version(path):
    text = path.read_text()
    if not text.startswith("---"):
        return None
    end = text.find("\n---", 3)
    block = text[3:end] if end != -1 else ""
    m = re.search(r"^version:\s*['\"]?([^'\"\s]+)", block, re.M)
    return m.group(1) if m else None


def json_files(root):
    found = [root / "mcpb" / "manifest.json"]
    for p in root.rglob("*.json"):
        if p.name in ("plugin.json", "marketplace.json") and not SKIP_DIRS & set(p.relative_to(root).parts):
            found.append(p)
    return [p for p in found if p.exists()]


def check(root):
    root = Path(root)
    v = canonical_version(root)
    mm = ".".join(v.split(".")[:2])
    errs = []

    skills = [root / "SKILL.md"] + sorted((root / "docs" / "skills").glob("*/SKILL.md"))
    for p in skills:
        if not p.exists():
            continue
        fv = frontmatter_version(p)
        if fv is not None and fv != v:
            errs.append(f"{p.relative_to(root)}: frontmatter version {fv}, Version.swift says {v}")

    readme = root / "README.md"
    if readme.exists():
        m = re.search(r"^#+\s*What's new in v?(\d+(?:\.\d+){1,2})\b", readme.read_text(), re.M)
        if m and m.group(1) not in (v, mm):
            errs.append(f"README.md: \"What's new in {m.group(1)}\" but Version.swift says {v} (expected {mm} or {v})")

    for p in json_files(root):
        try:
            data = json.loads(p.read_text())
        except ValueError as e:
            errs.append(f"{p.relative_to(root)}: invalid JSON ({e})")
            continue
        entries = [data] + [d for d in data.get("plugins", []) if isinstance(d, dict)]
        for d in entries:
            jv = d.get("version")
            if jv is not None and jv not in (v, PLACEHOLDER):
                errs.append(f"{p.relative_to(root)}: version {jv}, Version.swift says {v}")

    cl = root / "CHANGELOG.md"
    if cl.exists():
        text = cl.read_text()
        m = re.search(r"^## \[(\d+\.\d+\.\d+[^\]]*)\]", text, re.M)
        if m and m.group(1) != v:
            errs.append(f"CHANGELOG.md: newest section is [{m.group(1)}], Version.swift says {v}")
        m = re.search(r"^\[Unreleased\]:\s*\S+/compare/v([^.\s]+\.[^.\s]+\.[^.\s]+?)\.\.\.", text, re.M)
        if m and m.group(1) != v:
            errs.append(f"CHANGELOG.md: [Unreleased] link compares from v{m.group(1)}, Version.swift says {v}")

    return v, errs


def self_test():
    def build(base, skill="2.1.1", readme="2.1", manifest="0.0.0", cl="2.1.1", link="2.1.1"):
        (base / "pippin").mkdir()
        (base / "mcpb").mkdir()
        (base / "pippin" / "Version.swift").write_text('enum V { static let version = "2.1.1" }\n')
        (base / "SKILL.md").write_text(f"---\nname: x\nversion: {skill}\n---\n")
        (base / "README.md").write_text(f"# T\n\n## What's new in {readme}\n")
        (base / "mcpb" / "manifest.json").write_text(json.dumps({"version": manifest}))
        (base / "CHANGELOG.md").write_text(
            f"## [Unreleased]\n\n## [{cl}] - 2026-01-01\n\n[Unreleased]: https://x/compare/v{link}...HEAD\n"
        )

    cases = [
        ({}, 0),
        ({"readme": "2.1.1"}, 0),
        ({"manifest": "2.1.1"}, 0),
        ({"readme": "2.0.0"}, 1),
        ({"skill": "2.0.0"}, 1),
        ({"manifest": "2.0.0"}, 1),
        ({"cl": "2.1.0"}, 1),
        ({"link": "2.1.0"}, 1),
        ({"readme": "2.0.0", "skill": "2.0.0", "manifest": "1.0.0"}, 3),
    ]
    bad = 0
    for kwargs, want in cases:
        with tempfile.TemporaryDirectory() as d:
            build(Path(d), **kwargs)
            _, errs = check(d)
            if len(errs) != want:
                bad += 1
                print(f"self-test FAIL {kwargs}: wanted {want} errors, got {errs}")
    if bad:
        sys.exit(1)
    print(f"check-version-sync self-test: {len(cases)} cases ok")


def main(argv):
    if "--self-test" in argv:
        self_test()
        return
    args = [a for a in argv if not a.startswith("--")]
    root = Path(args[0]) if args else Path(__file__).resolve().parent.parent
    v, errs = check(root)
    if errs:
        print(f"❌ version drift (Version.swift = {v}):")
        for e in errs:
            print(f"  - {e}")
        print("Fix the files above to match Version.swift; see docs/skills/release/SKILL.md step 3.")
        sys.exit(1)
    print(f"✅ version-sync: all version references match {v}")


if __name__ == "__main__":
    main(sys.argv[1:])
