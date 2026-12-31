#!/usr/bin/env python3
"""version-sync check.

pippin/Version.swift is the single source of truth for the version. A release
bumps it, the CHANGELOG, the tag and the Homebrew tap, but nothing used to make
the README, the skill files or the extension manifest follow, so they went
stale (README still said 2.0.0 after 2.1.1 shipped). This check fails when:

  - SKILL.md files (repo root and docs/skills/*/) carry a frontmatter
    `version:` that differs from Version.swift.
  - README.md's "What's new in X" heading names neither the full version nor
    its MAJOR.MINOR (nor the next MAJOR.MINOR: the release-prep PR stages the
    heading before the bump, and release step 3 reconciles it with the bump).
  - mcpb/manifest.json (and any plugin.json / marketplace.json in the repo)
    has a `version` that is neither the 0.0.0 placeholder nor Version.swift.
    scripts/build-mcpb.sh stamps the real version at pack time.
  - plugin/ (the cross-harness plugin) is self-consistent: its manifests
    (`.claude-plugin/plugin.json`, `plugin.json`,
    `gemini-extension.json`, `package.json`) carry Version.swift's version, every MCP config points at
    `scripts/pippin-mcp.sh`, the launcher exists, the skill and README exist,
    and nothing in it is a symlink.
  - Every supported agent harness (the HARNESSES table in this file) has its
    files and is named in README.md, docs/plugin.md, plugin/README.md and the
    release skill, so adding or updating a harness cannot be half done.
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
import time
from pathlib import Path

PLACEHOLDER = "0.0.0"

# Every agent harness Pippin supports first-class. Adding a harness means
# adding a row here, its files under plugin/, and a mention in each doc below;
# the check then keeps all of that from being forgotten on later releases.
# name -> (regex that must appear in the docs, files that must exist)
HARNESSES = {
    "Claude Code": (r"Claude Code", ["plugin/.claude-plugin/plugin.json", "plugin/.mcp.json", ".claude-plugin/marketplace.json"]),
    "Codex": (r"Codex", ["plugin/plugin.json", "plugin/mcp.json", ".agents/plugins/marketplace.json"]),
    "Gemini CLI": (r"Gemini CLI", ["plugin/gemini-extension.json", "plugin/GEMINI.md"]),
    "Antigravity": (r"Antigravity", ["plugin/plugin.json", "plugin/mcp_config.json"]),
    "OpenClaw": (r"OpenClaw", ["plugin/plugin.json", "plugin/mcp.json"]),
    "Hermes": (r"Hermes", ["plugin/plugin.json", "plugin/mcp.json"]),
    "OpenCode": (r"OpenCode", []),
    "Pi": (r"\bPi\b", ["plugin/package.json"]),
    "T3 Code": (r"T3 Code", []),
}
HARNESS_DOCS = ["README.md", "docs/plugin.md", "plugin/README.md", "docs/skills/release/SKILL.md"]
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


def metadata_version(path):
    """Version under a `metadata:` block (the open Agent Skills layout).

    Walks the lines once. One regex for the whole block could split each
    indented line in several ways and took exponential time on blank ones.
    """
    text = path.read_text()
    if not text.startswith("---"):
        return None
    end = text.find("\n---", 3)
    block = text[3:end] if end != -1 else ""
    value = re.compile(r"\s*['\"]?([^'\"\s]+)")
    state = "outside"  # then "opened" by `metadata:`, then "inside" its indented lines
    start = 0
    for line in block.split("\n"):
        key = line.lstrip(" \t")
        if line.startswith("metadata:"):
            state = "outside" if line[len("metadata:"):].strip() else "opened"
        elif state == "opened" and not line.strip():
            pass  # blank lines may follow `metadata:`
        elif state != "outside" and key != line:
            state = "inside"
            if key.startswith("version:"):
                m = value.match(block, start + len(line) - len(key) + len("version:"))
                if m:
                    return m.group(1)
        else:
            state = "outside"
        start += len(line) + 1
    return None


def check_plugin(root, v):
    """Consistency of plugin/, the cross-harness plugin folder."""
    plugin = root / "plugin"
    if not plugin.is_dir():
        return []
    errs = []
    for need in ("README.md", "LICENSE", "scripts/pippin-mcp.sh", "skills/pippin-cli/SKILL.md"):
        if not (plugin / need).is_file():
            errs.append(f"plugin/{need}: missing")
    readme = plugin / "README.md"
    if readme.is_file():
        words = len(re.sub(r"```.*?```", "", readme.read_text(), flags=re.S).split())
        if words < 40:
            errs.append(f"plugin/README.md: {words} words outside code blocks, the Claude directory needs 40 or more")
    for p in plugin.rglob("*"):
        if p.is_symlink():
            errs.append(f"{p.relative_to(root)}: symlink (directories reject symlinks in plugins)")
    for name in (".claude-plugin/plugin.json", "plugin.json", "gemini-extension.json", "package.json"):
        f = plugin / name
        if not f.is_file():
            errs.append(f"plugin/{name}: missing")
            continue
        # Versions are compared by the generic JSON scan below.
    for name in (".mcp.json", "mcp.json", "mcp_config.json", "gemini-extension.json"):
        f = plugin / name
        if f.is_file():
            if "scripts/pippin-mcp.sh" not in f.read_text():
                errs.append(f"plugin/{name}: MCP server does not run scripts/pippin-mcp.sh")
        else:
            errs.append(f"plugin/{name}: missing")
    for name, (pattern, files) in HARNESSES.items():
        for rel in files:
            if not (root / rel).exists():
                errs.append(f"harness {name}: {rel} is missing")
        for doc in HARNESS_DOCS:
            f = root / doc
            if f.is_file() and not re.search(pattern, f.read_text()):
                errs.append(f"{doc}: does not mention {name} (supported harness list in scripts/check-version-sync.py)")
    return errs


def json_files(root):
    found = [root / "mcpb" / "manifest.json"]
    for rel in ("plugin/gemini-extension.json", "plugin/package.json"):
        found.append(root / rel)
    for p in root.rglob("*.json"):
        if p.name in ("plugin.json", "marketplace.json") and not SKIP_DIRS & set(p.relative_to(root).parts):
            found.append(p)
    return [p for p in found if p.exists()]


def check(root):
    root = Path(root)
    v = canonical_version(root)
    mm = ".".join(v.split(".")[:2])
    errs = []

    skills = (
        [root / "SKILL.md"]
        + sorted((root / "docs" / "skills").glob("*/SKILL.md"))
        + sorted((root / "plugin" / "skills").glob("*/SKILL.md"))
    )
    for p in skills:
        if not p.exists():
            continue
        fv = frontmatter_version(p) or metadata_version(p)
        if fv is not None and fv != v:
            errs.append(f"{p.relative_to(root)}: frontmatter version {fv}, Version.swift says {v}")

    readme = root / "README.md"
    if readme.exists():
        m = re.search(r"^#+\s*What's new in v?(\d+(?:\.\d+){1,2})\b", readme.read_text(), re.M)
        if m:
            major, minor = v.split(".")[:2]
            next_mm = f"{major}.{int(minor) + 1}"
            if m.group(1) not in (v, mm, next_mm):
                errs.append(
                    f"README.md: \"What's new in {m.group(1)}\" but Version.swift says {v} "
                    f"(expected {mm}, {v}, or {next_mm}, the staged heading of the release-prep PR)"
                )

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

    errs.extend(check_plugin(root, v))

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

    def build_plugin(base, plugin_version="2.1.1", launcher="scripts/pippin-mcp.sh", drop_doc_name=None):
        pl = base / "plugin"
        for d in (".claude-plugin", "scripts", "skills/pippin-cli"):
            (pl / d).mkdir(parents=True)
        (pl / "README.md").write_text("word " * 50)
        (pl / "LICENSE").write_text("x")
        (pl / "scripts" / "pippin-mcp.sh").write_text("#!/bin/sh\n")
        (pl / "skills" / "pippin-cli" / "SKILL.md").write_text("---\nname: s\nmetadata:\n  version: \"2.1.1\"\n---\n")
        for n in (".claude-plugin/plugin.json", "plugin.json", "gemini-extension.json", "package.json"):
            (pl / n).write_text(json.dumps({"version": plugin_version}))
        for n in (".mcp.json", "mcp.json", "mcp_config.json"):
            (pl / n).write_text(json.dumps({"args": [launcher]}))
        (pl / "GEMINI.md").write_text("x")
        for rel in (".claude-plugin/marketplace.json", ".agents/plugins/marketplace.json"):
            (base / rel).parent.mkdir(parents=True, exist_ok=True)
            (base / rel).write_text("{}")
        names = " ".join(n for n in ("Claude Code", "Codex", "Gemini CLI", "Antigravity", "OpenClaw", "Hermes", "OpenCode", "Pi", "T3 Code"))
        for doc in HARNESS_DOCS:
            if doc == "plugin/README.md":
                (base / doc).write_text("word " * 50 + names)
            else:
                (base / doc).parent.mkdir(parents=True, exist_ok=True)
                (base / doc).write_text(names)
        gem = json.loads((pl / "gemini-extension.json").read_text())
        gem["args"] = [launcher]
        (pl / "gemini-extension.json").write_text(json.dumps(gem))
        if drop_doc_name:
            for doc in HARNESS_DOCS:
                f = base / doc
                f.write_text(f.read_text().replace(drop_doc_name, ""))

    plugin_cases = [({}, 0), ({"plugin_version": "2.0.0"}, 4), ({"launcher": "run.sh"}, 4), ({"drop_doc_name": "Hermes"}, 4)]
    cases = [
        ({}, 0),
        ({"readme": "2.1.1"}, 0),
        ({"readme": "2.2"}, 0),
        ({"manifest": "2.1.1"}, 0),
        ({"readme": "2.0.0"}, 1),
        ({"readme": "2.3"}, 1),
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
    for kwargs, want in plugin_cases:
        with tempfile.TemporaryDirectory() as d:
            build(Path(d))
            build_plugin(Path(d), **kwargs)
            _, errs = check(d)
            if len(errs) != want:
                bad += 1
                print(f"self-test FAIL plugin {kwargs}: wanted {want} errors, got {errs}")

    # Frontmatter text -> the version metadata_version() reads from it.
    metadata_cases = [
        ('---\nname: s\nmetadata:\n  version: "2.1.1"\n---\n', "2.1.1"),
        ("---\nmetadata:\n  version: '2.1.1'\n---\n", "2.1.1"),
        ("---\nmetadata:\n\tversion: 2.1.1\n---\n", "2.1.1"),
        ("---\r\nmetadata:\r\n  version: 2.1.1\r\n---\r\n", "2.1.1"),
        ("---\nmetadata: \n  \n\n  tags: a, b\n  \n  nested:\n    x: 1\n  version: 2.1.1\n---\n", "2.1.1"),
        ("---\nmetadata:\n  version:\n    2.1.1\n---\n", "2.1.1"),
        ("---\nmetadata:\n  tags: a\nlicense: x\nmetadata:\n  version: 2.1.1\n---\n", "2.1.1"),
        ("---\nmetadata:\n  tags: a\nother:\n  version: 2.1.1\n---\n", None),
        ("---\nmetadata:\nversion: 2.1.1\n---\n", None),
        ("---\nmetadata:\n  version: \"\"\n---\n", None),
        ("---\nmetadata:\n  my-version: 2.1.1\n---\n", None),
        ("---\nname: s\n---\nmetadata:\n  version: 2.1.1\n", None),
        ("---\nmetadata:\n  version: 2.1.1\n", None),  # no end marker
        ("metadata:\n  version: 2.1.1\n", None),  # no frontmatter
    ]
    # Whitespace that made the old regex take exponential time. The short case
    # took it seconds, so a relapse fails here instead of hanging on the long one.
    blank_cases = [("---\nmetadata:\n" + "\t\t\n" * n + "x\n---\n", None) for n in (26, 50_000)]
    with tempfile.TemporaryDirectory() as d:
        f = Path(d) / "SKILL.md"
        for text, want in metadata_cases + blank_cases:
            f.write_bytes(text.encode())
            began = time.monotonic()
            got = metadata_version(f)
            took = time.monotonic() - began
            if got != want or took > 1:
                bad += 1
                print(f"self-test FAIL metadata {text[:60]!r}: wanted {want}, got {got} in {took:.1f}s")
                if took > 1:
                    break
    if bad:
        sys.exit(1)
    total = len(cases) + len(plugin_cases) + len(metadata_cases) + len(blank_cases)
    print(f"check-version-sync self-test: {total} cases ok")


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
