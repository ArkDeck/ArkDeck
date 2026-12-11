#!/usr/bin/env python3
"""Contract and regression tests for hack/check_repo.py and hack/check-repo.sh."""

from __future__ import annotations

import hashlib
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO_ROOT / "hack"))

import check_repo  # noqa: E402


class CheckRepoUnitTests(unittest.TestCase):
    def _minimal_repo(self, root: Path) -> None:
        (root / "api" / "contracts").mkdir(parents=True)
        (root / "hack").mkdir(parents=True)
        (root / "api" / "contracts" / "capability-registry.yaml").write_text(
            "registry: CAPABILITY-REGISTRY-1.0.0\n"
            "capabilities:\n"
            "  - id: core-foundation\n"
            "    release: required\n"
            "    requires: []\n"
            "  - id: optional-feature\n"
            "    release: optional\n"
            "    requires: [core-foundation]\n",
            encoding="utf-8",
        )
        (root / "hack" / "README.md").write_text(
            "# hack/\n\n- `README.md`\n",
            encoding="utf-8",
        )

    def test_minimal_clean_tree_passes(self) -> None:
        with tempfile.TemporaryDirectory(prefix="check-repo-clean-") as tmp:
            root = Path(tmp)
            self._minimal_repo(root)
            self.assertEqual(
                check_repo.run_all_checks(root, run_generators=False),
                [],
            )

    def test_retired_sdd_and_governance_paths_are_rejected(self) -> None:
        for retired in (
            "openspec/README.md",
            "docs/ArchitectureRules.md",
            "docs/archive/PRODUCT-LOOP.md",
            "hack/agent-guides/instructions.md",
            "hack/check-sdd.sh",
            "tools/experiments/host_loop/__init__.py",
            ".github/workflows/sdd-guard.yml",
        ):
            with self.subTest(retired=retired), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                self._minimal_repo(root)
                target = root / retired
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_text("retired\n", encoding="utf-8")
                errors = check_repo.run_all_checks(root, run_generators=False)
                self.assertTrue(
                    any("retired SDD/doc-governance path" in err for err in errors),
                    errors,
                )

    def test_duplicate_yaml_and_json_keys_fail_closed(self) -> None:
        with tempfile.TemporaryDirectory(prefix="check-repo-dup-") as tmp:
            root = Path(tmp)
            self._minimal_repo(root)
            (root / "api" / "contracts" / "dup.yaml").write_text(
                "a: 1\na: 2\n", encoding="utf-8"
            )
            (root / "api" / "contracts" / "dup.json").write_text(
                '{"x": 1, "x": 2}\n', encoding="utf-8"
            )
            (root / "api" / "contracts" / "empty.yaml").write_text(
                "# only comment\n", encoding="utf-8"
            )
            errors = check_repo.run_all_checks(root, run_generators=False)
            self.assertTrue(any("duplicate mapping key" in e for e in errors), errors)
            self.assertTrue(any("duplicate JSON object key" in e for e in errors), errors)
            self.assertTrue(any("empty or null" in e for e in errors), errors)

    def test_capability_registry_detects_unknown_dependency_and_cycle(self) -> None:
        with tempfile.TemporaryDirectory(prefix="check-repo-caps-") as tmp:
            root = Path(tmp)
            self._minimal_repo(root)
            (root / "api" / "contracts" / "capability-registry.yaml").write_text(
                "registry: CAPABILITY-REGISTRY-1.0.0\n"
                "capabilities:\n"
                "  - id: a\n"
                "    release: required\n"
                "    requires: [b, ghost]\n"
                "  - id: b\n"
                "    release: optional\n"
                "    requires: [a]\n",
                encoding="utf-8",
            )
            errors = check_repo.run_all_checks(root, run_generators=False)
            self.assertTrue(
                any("unknown capability ghost" in e for e in errors), errors
            )
            self.assertTrue(any("cycle detected" in e for e in errors), errors)

    def test_api_contracts_reject_dangling_openspec_references_and_hash_drift(self) -> None:
        with tempfile.TemporaryDirectory(prefix="check-repo-api-") as tmp:
            root = Path(tmp)
            self._minimal_repo(root)
            (root / "api" / "contracts" / "sample.yaml").write_text(
                "ref: openspec/specs/trace/spec.md\n", encoding="utf-8"
            )
            rep_dir = (
                root
                / "api"
                / "integrations"
                / "openharmony"
                / "trace-probes"
                / "representations"
                / "1.0.0"
            )
            base_dir = (
                root
                / "api"
                / "integrations"
                / "openharmony"
                / "trace-probes"
                / "1.0.0"
            )
            rep_dir.mkdir(parents=True)
            base_dir.mkdir(parents=True)
            reg_bytes = b'{"id": "probe"}\n'
            (base_dir / "registry.yaml").write_bytes(reg_bytes)
            (base_dir / "resources.json").write_bytes(b'{"resources": []}\n')
            (rep_dir / "registry.json").write_text(
                json.dumps(
                    {
                        "baseRegistry": {
                            "path": "api/integrations/openharmony/trace-probes/1.0.0/registry.yaml",
                            "sha256": hashlib.sha256(reg_bytes).hexdigest(),
                            "resourcesPath": "api/integrations/openharmony/trace-probes/1.0.0/resources.json",
                            "resourcesSha256": "0" * 64,
                        }
                    }
                ),
                encoding="utf-8",
            )
            errors = check_repo.run_all_checks(root, run_generators=False)
            self.assertTrue(
                any("references retired openspec/ path" in e for e in errors), errors
            )
            self.assertTrue(
                any("baseRegistry.resourcesSha256 mismatch" in e for e in errors),
                errors,
            )

    def test_source_hygiene_rejects_real_home_paths_conflicts_and_secrets(self) -> None:
        with tempfile.TemporaryDirectory(prefix="check-repo-hygiene-") as tmp:
            root = Path(tmp)
            self._minimal_repo(root)
            (root / "src").mkdir()
            # Allowed synthetic placeholder passes.
            (root / "src" / "ok.txt").write_text(
                "fixture path /Users/alice/Library/Logs and /Users/fixture/app\n",
                encoding="utf-8",
            )
            self.assertEqual(
                check_repo.run_all_checks(root, run_generators=False), []
            )

            # Real username, merge marker, and private key in non-test file fail.
            (root / "src" / "leak.txt").write_text(
                "path=/Users/" + "johndoe_workstation/secret\n"
                + "<<<<<<" + "< HEAD\n"
                + "-----BEGIN" + " RSA PRIVATE KEY-----\n",
                encoding="utf-8",
            )
            errors = check_repo.run_all_checks(root, run_generators=False)
            self.assertTrue(
                any("unredacted workstation user path" in e for e in errors), errors
            )
            self.assertTrue(
                any("unresolved Git merge conflict marker" in e for e in errors),
                errors,
            )
            self.assertTrue(
                any("private key PEM block" in e for e in errors), errors
            )

    def test_hack_boundary_map_requires_new_entries_and_forbids_retired_ones(self) -> None:
        with tempfile.TemporaryDirectory(prefix="check-repo-hack-") as tmp:
            root = Path(tmp)
            self._minimal_repo(root)
            (root / "hack" / "new_tool.py").write_text("# tool\n", encoding="utf-8")
            (root / "hack" / "README.md").write_text(
                "# hack/\n\n- `README.md`\n- `check_sdd.py`\n",
                encoding="utf-8",
            )
            errors = check_repo.run_all_checks(root, run_generators=False)
            self.assertTrue(
                any("missing boundary-map entry for hack/new_tool.py" in e for e in errors),
                errors,
            )
            self.assertTrue(
                any("still lists retired SDD entry `check_sdd.py`" in e for e in errors),
                errors,
            )

    def test_live_repository_passes_all_checks_and_catalog_generator_suite(self) -> None:
        errors = check_repo.run_all_checks(REPO_ROOT, run_generators=True)
        self.assertEqual(errors, [], "\n".join(errors))

        completed = subprocess.run(
            [
                sys.executable,
                "-m",
                "unittest",
                "discover",
                "-s",
                str(REPO_ROOT / "hack" / "catalog_gen"),
                "-p",
                "test_*.py",
            ],
            cwd=REPO_ROOT,
            check=False,
            capture_output=True,
            text=True,
        )
        self.assertEqual(
            completed.returncode,
            0,
            f"catalog_gen unit tests failed:\n{completed.stdout}\n{completed.stderr}",
        )

    def test_shell_entry_preflight_fails_closed_on_missing_interpreter(self) -> None:
        env = dict(os.environ)
        env["ARKDECK_PYTHON"] = "/nonexistent/arkdeck-python"
        completed = subprocess.run(
            ["sh", str(REPO_ROOT / "hack" / "check-repo.sh")],
            cwd=REPO_ROOT,
            env=env,
            check=False,
            capture_output=True,
            text=True,
        )
        self.assertEqual(completed.returncode, 2)
        self.assertIn("check-repo: preflight failed", completed.stderr)


if __name__ == "__main__":
    unittest.main(verbosity=2)
