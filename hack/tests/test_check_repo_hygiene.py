#!/usr/bin/env python3
"""Unit tests for hack/check_repo_hygiene.py (stdlib-only)."""

from __future__ import annotations

import pathlib
import sys
import tempfile
import unittest

HACK_DIR = pathlib.Path(__file__).resolve().parent.parent
if str(HACK_DIR) not in sys.path:
    sys.path.insert(0, str(HACK_DIR))

import check_repo_hygiene as hygiene


class RepoHygieneTests(unittest.TestCase):
    def _make_repo(self) -> tempfile.TemporaryDirectory[str]:
        return tempfile.TemporaryDirectory(prefix="arkdeck-hygiene-test-")

    def test_valid_relative_links_pass_and_broken_links_fail(self):
        with self._make_repo() as tmp:
            root = pathlib.Path(tmp)
            (root / "docs").mkdir()
            (root / "docs" / "real.md").write_text("# Real\n", encoding="utf-8")
            (root / "README.md").write_text(
                "See [real](docs/real.md#section) and `inline [fake](nope.md)`.\n"
                "```md\n[fenced](also-nope.md)\n```\n",
                encoding="utf-8",
            )
            self.assertEqual(hygiene.check_active_markdown_links(root), [])

            (root / "README.md").write_text(
                "Broken [link](docs/missing.md) here.\n", encoding="utf-8"
            )
            errors = hygiene.check_active_markdown_links(root)
            self.assertEqual(len(errors), 1)
            self.assertIn("broken relative link -> docs/missing.md", errors[0])

    def test_archive_and_changes_markdown_are_exempt_from_link_check(self):
        with self._make_repo() as tmp:
            root = pathlib.Path(tmp)
            (root / "openspec" / "changes" / "chg-1").mkdir(parents=True)
            (root / "openspec" / "changes" / "chg-1" / "proposal.md").write_text(
                "[historical](missing.md)\n", encoding="utf-8"
            )
            (root / "docs" / "archive").mkdir(parents=True)
            (root / "docs" / "archive" / "old.md").write_text(
                "[old](missing.md)\n", encoding="utf-8"
            )
            self.assertEqual(hygiene.check_active_markdown_links(root), [])

    def test_host_pii_and_private_key_detection(self):
        with self._make_repo() as tmp:
            root = pathlib.Path(tmp)
            (root / "docs").mkdir()
            (root / "docs" / "ok.md").write_text(
                "Use `/Users/your-name/proj` or `/Users/Shared/tool`.\n",
                encoding="utf-8",
            )
            self.assertEqual(hygiene.check_host_pii_and_secrets(root), [])

            (root / "docs" / "leak.md").write_text(
                "Ran from /Users/" + "realperson/dev and C:\\Users\\" + "realperson\\src\n",
                encoding="utf-8",
            )
            errors = hygiene.check_host_pii_and_secrets(root)
            self.assertEqual(len(errors), 2)
            self.assertTrue(any("/Users/realperson" in e for e in errors))
            self.assertTrue(any("Users\\realperson" in e for e in errors))

            (root / "docs" / "key.md").write_text(
                "-----BEGIN OPENSSH PRIVATE KEY-----\n", encoding="utf-8"
            )
            key_errors = hygiene.check_host_pii_and_secrets(root)
            self.assertTrue(any("private key header" in e for e in key_errors))

    def test_retired_instruction_tokens_rejected_in_agents_md(self):
        with self._make_repo() as tmp:
            root = pathlib.Path(tmp)
            (root / "AGENTS.md").write_text(
                "# Agent Guide\nKeep tasks concise.\n", encoding="utf-8"
            )
            self.assertEqual(hygiene.check_agent_instruction_tokens(root), [])

            (root / "AGENTS.md").write_text(
                "# Agent Guide\nAdd Scope-Extension: and Status: in_progress.\n",
                encoding="utf-8",
            )
            errors = hygiene.check_agent_instruction_tokens(root)
            self.assertEqual(len(errors), 2)
            self.assertTrue(any("Scope-Extension:" in e for e in errors))
            self.assertTrue(any("Status: in_progress" in e for e in errors))


if __name__ == "__main__":
    unittest.main(verbosity=2)
