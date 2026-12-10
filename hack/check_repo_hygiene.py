#!/usr/bin/env python3
"""Read-only repository hygiene linter (stdlib-only).

Converts previously prose-only rules from AGENTS.md, CONTRIBUTING.md, and
hack/agent-guides/ into deterministic checks:
  1. Active Markdown docs contain no broken relative file links.
  2. Tracked active non-test/non-fixture files contain no unredacted host
     home paths (/Users/<name>, C:\\Users\\<name>) or PEM private keys.
  3. Root agent instructions (AGENTS.md, hack/agent-guides/*.md) contain no
     retired or contradictory governance/architecture tokens.

Exit code: 0 = pass, 1 = one or more violations.
"""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent

LINK_RE = re.compile(r"!?\[[^\]]*\]\(([^)\s]+)(?:\s+\"[^\"]*\")?\)")
INLINE_CODE_RE = re.compile(r"`[^`]*`")
MAC_HOME_RE = re.compile(r"(?<![A-Za-z0-9_])/Users/([A-Za-z0-9._<>-]+)")
WIN_HOME_RE = re.compile(r"(?<![A-Za-z0-9_])[A-Za-z]:\\\\?Users\\\\?([A-Za-z0-9._<>-]+)")
PRIVATE_KEY_RE = re.compile(
    r"-----BEGIN (?:RSA |EC |DSA |OPENSSH |ENCRYPTED )?PRIVATE KEY-----"
)

ALLOWED_SYNTHETIC_USERS = frozenset({
    "Shared",
    "<user>",
    "<name>",
    "<username>",
    "your-name",
    "example",
    "alice",
    "dev",
    "...",
})

RETIRED_INSTRUCTION_TOKENS = (
    ("check_pr_paths", "retired path guardrail (CHG-2026-077)"),
    ("Scope-Extension:", "retired scope-extension trailer (CHG-2026-077)"),
    ("ArkDeckHarness", "permanently forbidden in-process decision plane (CHG-2026-064)"),
    ("rust/crates/", "retired Rust workspace (CHG-2026-089)"),
    ("windows/scripts/", "retired Windows workspace (CHG-2026-089)"),
    ("Status: in_progress", "illegal task status spelling; check_sdd.py requires in-progress"),
    ("Status:in_progress", "illegal task status spelling; check_sdd.py requires in-progress"),
)

SKIP_DIR_NAMES = frozenset({
    ".git",
    ".build",
    ".swiftpm",
    ".venv-sdd",
    "DerivedData",
    "__pycache__",
})

SCAN_EXTENSIONS = frozenset({".md", ".yaml", ".yml", ".json", ".swift", ".py", ".sh"})


def _is_skipped_dir(rel_parts: tuple[str, ...]) -> bool:
    return any(part in SKIP_DIR_NAMES for part in rel_parts)


def _iter_active_markdown(repo_root: Path) -> list[Path]:
    results: list[Path] = []
    for path in sorted(repo_root.rglob("*.md")):
        if not path.is_file():
            continue
        rel = path.relative_to(repo_root)
        if _is_skipped_dir(rel.parts):
            continue
        rel_posix = rel.as_posix()
        if rel_posix.startswith(("openspec/changes/", "docs/archive/")):
            continue
        results.append(path)
    return results


def _strip_fenced_and_inline_code(text: str) -> list[tuple[int, str]]:
    out: list[tuple[int, str]] = []
    in_fence = False
    for lineno, line in enumerate(text.splitlines(), 1):
        stripped = line.strip()
        if stripped.startswith("```") or stripped.startswith("~~~"):
            in_fence = not in_fence
            continue
        if in_fence:
            continue
        out.append((lineno, INLINE_CODE_RE.sub("", line)))
    return out


def check_active_markdown_links(repo_root: Path) -> list[str]:
    errors: list[str] = []
    repo_resolved = repo_root.resolve()
    for md_path in _iter_active_markdown(repo_root):
        rel = md_path.relative_to(repo_root).as_posix()
        text = md_path.read_text(encoding="utf-8", errors="replace")
        for lineno, line in _strip_fenced_and_inline_code(text):
            for match in LINK_RE.finditer(line):
                target = match.group(1).strip()
                if target.startswith(("http://", "https://", "mailto:", "file://", "#")):
                    continue
                path_part = target.split("#", 1)[0].split("?", 1)[0]
                if not path_part:
                    continue
                resolved = (md_path.parent / path_part).resolve()
                try:
                    resolved.relative_to(repo_resolved)
                except ValueError:
                    errors.append(
                        f"ERROR {rel}:{lineno}: relative link escapes repository: {target}"
                    )
                    continue
                if not resolved.exists():
                    errors.append(
                        f"ERROR {rel}:{lineno}: broken relative link -> {target}"
                    )
    return errors


def _is_test_or_fixture(rel_posix: str, name: str) -> bool:
    if rel_posix.startswith((
        "openspec/changes/",
        "docs/archive/",
        "apple/Packages/ArkDeckKit/Tests/",
        "apple/ArkDeckAppUITests/",
        "test/",
    )):
        return True
    if name.startswith("test_") and name.endswith(".py"):
        return True
    if "/Fixtures/" in rel_posix or "/fixtures/" in rel_posix:
        return True
    if rel_posix in {
        "hack/check_repo_hygiene.py",
        "hack/bench/baseline.py",
        "tools/experiments/gj_record/redact.py",
    }:
        return True
    return False


def check_host_pii_and_secrets(repo_root: Path) -> list[str]:
    errors: list[str] = []
    for path in sorted(repo_root.rglob("*")):
        if not path.is_file() or path.suffix.lower() not in SCAN_EXTENSIONS:
            continue
        rel = path.relative_to(repo_root)
        if _is_skipped_dir(rel.parts):
            continue
        rel_posix = rel.as_posix()
        if _is_test_or_fixture(rel_posix, path.name):
            continue
        try:
            text = path.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            continue
        for lineno, line in enumerate(text.splitlines(), 1):
            if PRIVATE_KEY_RE.search(line):
                errors.append(
                    f"ERROR {rel_posix}:{lineno}: private key header must not be committed"
                )
            for match in MAC_HOME_RE.finditer(line):
                user = match.group(1)
                if user not in ALLOWED_SYNTHETIC_USERS:
                    errors.append(
                        f"ERROR {rel_posix}:{lineno}: unredacted macOS home path /Users/{user}"
                    )
            for match in WIN_HOME_RE.finditer(line):
                user = match.group(1)
                if user not in ALLOWED_SYNTHETIC_USERS:
                    errors.append(
                        f"ERROR {rel_posix}:{lineno}: unredacted Windows home path Users\\{user}"
                    )
    return errors


def check_agent_instruction_tokens(repo_root: Path) -> list[str]:
    errors: list[str] = []
    candidates: list[Path] = []
    root_agents = repo_root / "AGENTS.md"
    if root_agents.is_file():
        candidates.append(root_agents)
    guides_dir = repo_root / "hack" / "agent-guides"
    if guides_dir.is_dir():
        candidates.extend(sorted(guides_dir.glob("*.md")))

    for path in candidates:
        rel = path.relative_to(repo_root).as_posix()
        for lineno, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            for token, reason in RETIRED_INSTRUCTION_TOKENS:
                if token in line:
                    errors.append(
                        f"ERROR {rel}:{lineno}: retired/contradictory token {token!r} ({reason})"
                    )
    return errors


def run_all_checks(repo_root: Path) -> list[str]:
    errors: list[str] = []
    errors.extend(check_active_markdown_links(repo_root))
    errors.extend(check_host_pii_and_secrets(repo_root))
    errors.extend(check_agent_instruction_tokens(repo_root))
    return errors


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="ArkDeck repo hygiene linter")
    parser.add_argument(
        "--repo-root",
        type=Path,
        default=REPO_ROOT,
        help="Repository root to inspect (default: current repository)",
    )
    args = parser.parse_args(argv)
    errors = run_all_checks(args.repo_root.resolve())
    for item in errors:
        print(item)
    print(f"check_repo_hygiene: {len(errors)} error(s)")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
