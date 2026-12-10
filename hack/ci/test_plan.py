#!/usr/bin/env python3
"""Contract tests for the shared local/GitHub CI planner."""

from __future__ import annotations

import json
import importlib.util
import itertools
import os
import pathlib
import re
import subprocess
import sys
import tempfile
import textwrap
import unittest
from unittest import mock


SCRIPT = pathlib.Path(__file__).with_name("plan.py")
SPEC = importlib.util.spec_from_file_location("arkdeck_ci_plan", SCRIPT)
assert SPEC is not None and SPEC.loader is not None
PLAN = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = PLAN
SPEC.loader.exec_module(PLAN)


class PathClassificationTests(unittest.TestCase):
    def assert_lanes(
        self, paths, *, swift: bool, app: bool, ds: bool
    ):
        selection = PLAN.classify_paths(paths)
        self.assertEqual(selection.swift, swift)
        self.assertEqual(selection.app, app)
        self.assertEqual(selection.ds, ds)

    def test_docs_outside_interaction_inputs_select_no_lane(self):
        self.assert_lanes(
            ["README.md", "docs/README.md"],
            swift=False,
            app=False,
            ds=False,
        )

    def test_historical_acceptance_records_select_no_lane(self):
        self.assert_lanes([
            "docs/design/cross-platform/windows-phase-a-runbook.md",
            "docs/design/cross-platform/windows-remaining.md",
            "docs/design/references/v1.6-goal/gj-headless-rerun-2026-10-06-windows.json",
            "openspec/changes/chg-2026-074-shared-rust-runtime-core/evidence/runs/TASK-XPA-006/windows-gj1-2026-10-06-run.md",
            "openspec/changes/chg-2026-074-shared-rust-runtime-core/evidence/windows-remaining.md",
        ], swift=False, app=False, ds=False)

    def test_interaction_inventory_and_direct_design_reads_remain_selected(self):
        root = SCRIPT.resolve().parents[2]
        coverage = json.loads((root / "docs/design/implementation-coverage.json").read_text())
        inputs = coverage["designInputs"] + coverage["previewFiles"]
        for test in (root / PLAN.DS_PACKAGE_DIR / "scripts").glob("*interactions.test.mjs"):
            inputs.extend(re.findall(r"read\(['\"](docs/design/[^'\"]+)['\"]\)", test.read_text()))
        inputs.extend([
            "docs/design/arkdeck-ds/new-input.tsx",
            "catalog/operations/new-operation.json",
            "apple/ArkDeck.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved",
        ])
        for path in inputs:
            with self.subTest(path=path):
                self.assertTrue(PLAN.classify_paths([path]).ds)

    def test_design_docs_run_ds_lane_without_compiled_lanes(self):
        for path in (
            "docs/design/prototype.html",
            "docs/design/implementation-coverage.json",
            "docs/design/arkdeck-ds/scripts/workspace-interactions.test.mjs",
            "docs/design/arkdeck-ds/package.json",
        ):
            with self.subTest(path=path):
                self.assert_lanes([path], swift=False, app=False, ds=True)

    def test_package_tests_run_swift_without_rebuilding_app(self):
        self.assert_lanes(
            ["apple/Packages/ArkDeckKit/Tests/ArkDeckCoreTests/SHA256HexTests.swift"],
            swift=True,
            app=False,
            ds=True,
        )

    def test_app_package_target_sources_run_both_composition_lanes(self):
        for target in (
            "ArkDeckClientKit",
            "ArkDeckCore",
            "ArkDeckTraceAdapter",
        ):
            with self.subTest(target=target):
                self.assert_lanes(
                    [f"apple/Packages/ArkDeckKit/Sources/{target}/Example.swift"],
                    swift=True,
                    app=True,
                    ds=True,
                )

    def test_non_app_package_targets_skip_redundant_xcode_lane(self):
        for path in (
            "apple/Packages/ArkDeckKit/Sources/ArkDeckRuntime/RuntimeJobEngine.swift",
            "apple/Packages/ArkDeckKit/Sources/ArkDeckCLI/ArkDeckCLI.swift",
            "apple/Packages/ArkDeckKit/Tests/ArkDeckFakeHDCFixture/main.swift",
            "apple/Packages/ArkDeckKit/LaunchAgents/README.md",
        ):
            with self.subTest(path=path):
                self.assert_lanes([path], swift=True, app=False, ds=True)

    def test_package_manifest_runs_both_composition_lanes(self):
        for path in (
            "apple/Packages/ArkDeckKit/Package.swift",
            "apple/Packages/ArkDeckKit/Package.resolved",
        ):
            with self.subTest(path=path):
                self.assert_lanes([path], swift=True, app=True, ds=True)

    def test_app_and_ui_tests_run_xcode_and_ds_lanes(self):
        # The ds half is the PR #1606 regression pin: an ArkDeckApp-only diff
        # merged all-green while breaking two @arkdeck/ds interaction tests,
        # because no lane ran the suite that reads these sources.
        self.assert_lanes(
            ["apple/ArkDeckApp/Features/Flash/FlashWorkspaceView.swift"],
            swift=False,
            app=True,
            ds=True,
        )
        self.assert_lanes(
            ["apple/ArkDeckAppUITests/AppShell/AppShellUITests.swift"],
            swift=False,
            app=True,
            ds=True,
        )

    def test_xcode_project_changes_skip_uninvolved_lanes(self):
        self.assert_lanes(
            ["apple/ArkDeck.xcodeproj/project.pbxproj"], swift=False, app=True, ds=False
        )

    def test_planner_and_workflow_changes_cannot_self_skip(self):
        for path in (
            "hack/ci/plan.py",
            "hack/ci/test_plan.py",
            "hack/tests/test_agent_pr_workflow.py",
            ".github/workflows/swift-ci.yml",
        ):
            with self.subTest(path=path):
                self.assert_lanes([path], swift=True, app=True, ds=True)

    def test_catalog_api_fixture_and_generator_changes_select_swift(self):
        for path in (
            "api/control/methods/doctor.json",
            "catalog/operations/observe.device.json",
            "catalog/profiles/default.json",
            "catalog/generated/effect-authorization-matrix.md",
            "hack/catalog_gen/generate.py",
            "test/fixtures/runtime-update/states.json",
        ):
            with self.subTest(path=path):
                self.assert_lanes(
                    [path],
                    swift=True,
                    app=False,
                    ds=path.startswith("catalog/operations/"),
                )

    def test_every_bundle_contract_selects_swift(self):
        root = SCRIPT.resolve().parents[2]
        paths = sorted(
            path.relative_to(root).as_posix()
            for path in (root / "api/contracts").iterdir()
            if path.is_file()
        )
        self.assertIn("api/contracts/app-product-capability-registry.yaml", paths)
        self.assertIn("api/contracts/cli-feature-coverage.json", paths)
        for path in paths + ["api/contracts/a-future-product.json"]:
            with self.subTest(path=path):
                self.assert_lanes([path], swift=True, app=False, ds=False)

    def test_helper_packaging_changes_select_swift(self):
        for path in (
            "apple/Packages/ArkDeckKit/Distribution/macOS/build-helpers.sh",
            "apple/Packages/ArkDeckKit/Distribution/macOS/build-local-helpers.sh",
            "apple/Packages/ArkDeckKit/Distribution/macOS/package-swift-helpers.sh",
            "apple/Packages/ArkDeckKit/Resources/OpenHarmonyNativeCodeSign/arkdeck-code-sign-enable",
            "apple/Packages/ArkDeckKit/Distribution/macOS/ArkDeckAgent.entitlements",
        ):
            with self.subTest(path=path):
                self.assert_lanes([path], swift=True, app=False, ds=True)

    def test_release_pipeline_changes_select_swift(self):
        for path in (
            "hack/release/build_macos_release.py",
            "hack/release/test_build_macos_release.py",
            "hack/release/release-version.json",
        ):
            with self.subTest(path=path):
                self.assert_lanes([path], swift=True, app=False, ds=False)
                plan = PLAN.CIPlan(
                    PLAN.classify_paths([path]), "0" * 40, "1" * 40, "test", "test", (path,)
                )
                self.assertTrue(PLAN.selects_release_tests(plan))

    def test_ordinary_swift_sources_skip_release_pipeline_tests_while_fail_closed_runs_them(self):
        ordinary = ("apple/Packages/ArkDeckKit/Sources/ArkDeckCore/Example.swift",)
        plan = PLAN.CIPlan(
            PLAN.classify_paths(ordinary), "0" * 40, "1" * 40, "test", "test", ordinary
        )
        self.assertFalse(PLAN.selects_release_tests(plan))
        fail_closed = PLAN._all_lanes_plan(
            head_revision="1" * 40, base_kind="test", reason="fail-closed"
        )
        self.assertTrue(PLAN.selects_release_tests(fail_closed))


class LightweightGateTests(unittest.TestCase):
    def test_compiled_output_covers_every_lane_combination(self):
        for flags in itertools.product((False, True), repeat=3):
            with self.subTest(flags=flags), tempfile.TemporaryDirectory() as directory:
                lanes = PLAN.LaneSelection(*flags)
                expected = any((lanes.swift, lanes.app))
                plan = PLAN.CIPlan(lanes, "0" * 40, "1" * 40, "test", "test", ())
                output = pathlib.Path(directory) / "output"
                PLAN._append_github_output(output, plan)
                self.assertIs(plan.as_dict()["compiled"], expected)
                self.assertIn(f"compiled={str(expected).lower()}\n", output.read_text())

    def test_actual_gate_skips_only_successful_lightweight_plan(self):
        workflow = (SCRIPT.resolve().parents[2] / ".github/workflows/swift-ci.yml").read_text()
        condition = re.search(r"^  swift:\n    if: (.+)$", workflow, re.M)[1]
        for result in ("success", "failure", "cancelled", "skipped", ""):
            for compiled in ("false", "true", "", "unknown"):
                with self.subTest(result=result, compiled=compiled):
                    # Evaluate the checked-in predicate with actual needs facts,
                    # rather than maintaining a second copy of its expression.
                    expression = condition.replace("needs.plan.result", repr(result))
                    expression = expression.replace("needs.plan.outputs.compiled", repr(compiled))
                    expression = expression.replace("always()", "True").replace("&&", "and").replace("||", "or")
                    runs = eval(expression, {"__builtins__": {}}, {})
                    self.assertEqual(runs, (result, compiled) != ("success", "false"))

    def test_actual_aggregate_rejects_failed_or_unexpectedly_skipped_lanes(self):
        workflow = (SCRIPT.resolve().parents[2] / ".github/workflows/swift-ci.yml").read_text()
        step = workflow.split("      - name: Require every selected lane\n", 1)[1]
        script = textwrap.dedent(step.split("        run: |\n", 1)[1].split("      - name:", 1)[0])
        baseline = {"PLAN_RESULT": "success"}
        for lane in ("SWIFT", "APP"):
            baseline[f"{lane}_SELECTED"] = "false"
            baseline[f"{lane}_RESULT"] = "skipped"
        cases = [(baseline, True)]
        for result in ("failure", "cancelled", "skipped", ""):
            cases.append((baseline | {"PLAN_RESULT": result}, False))
        for lane in ("SWIFT", "APP"):
            for selected in ("true", "false"):
                for result in ("success", "failure", "cancelled", "skipped"):
                    facts = baseline | {f"{lane}_SELECTED": selected, f"{lane}_RESULT": result}
                    cases.append((facts, result == ("success" if selected == "true" else "skipped")))
        for facts, passes in cases:
            with self.subTest(facts=facts):
                result = subprocess.run(["sh", "-c", script], env=os.environ | facts, capture_output=True)
                self.assertEqual(result.returncode == 0, passes, result.stderr)


class GitPlanTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.temporary.name)
        self.git("init", "-q")
        self.git("config", "user.email", "ci@example.invalid")
        self.git("config", "user.name", "CI Test")
        (self.root / "README.md").write_text("base\n", encoding="utf-8")
        self.git("add", "README.md")
        self.git("commit", "-qm", "base")
        self.base = self.oid("HEAD")
        self.git("branch", "-M", "main")
        self.git("update-ref", "refs/remotes/origin/main", self.base)

    def tearDown(self):
        self.temporary.cleanup()

    def git(self, *arguments: str) -> str:
        return subprocess.run(
            ["git", *arguments],
            cwd=self.root,
            check=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        ).stdout.strip()

    def oid(self, revision: str) -> str:
        return self.git("rev-parse", revision)

    def commit_file(self, path: str, contents: str) -> str:
        target = self.root / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(contents, encoding="utf-8")
        self.git("add", path)
        self.git("commit", "-qm", f"change {path}")
        return self.oid("HEAD")

    def event(self, *, before: str, after: str, ref: str) -> dict[str, str]:
        return {"before": before, "after": after, "ref": ref}

    def queue_event(self, head=None, base=None):
        return {"action": "checks_requested", "merge_group": {
            "head_sha": head or self.oid("HEAD"), "base_sha": base or self.base,
            "head_ref": "refs/heads/gh-readonly-queue/main/pr-23",
            "base_ref": "refs/heads/main",
        }}

    def test_merge_group_covers_all_queued_changes_after_main_advances(self):
        lower = self.commit_file("apple/Packages/ArkDeckKit/Tests/Lower.swift", "lower")
        head = self.commit_file("apple/ArkDeckApp/Upper.swift", "upper")
        self.git("update-ref", "refs/remotes/origin/main", lower)
        result = PLAN.plan_from_event(self.root, self.queue_event())
        self.assertEqual(result.base_revision, self.base)
        self.assertEqual(result.head_revision, head)
        self.assertTrue(result.lanes.swift)
        self.assertTrue(result.lanes.app)
        self.assertEqual(set(result.changed_files), {
            "apple/Packages/ArkDeckKit/Tests/Lower.swift", "apple/ArkDeckApp/Upper.swift"})

    def test_merge_group_docs_only_selects_no_compiled_lane(self):
        self.commit_file("docs/example.md", "docs")
        result = PLAN.plan_from_event(self.root, self.queue_event(), last_success="f" * 40)
        self.assertEqual(result.lanes, PLAN.LaneSelection(False, False, False))

    def test_merge_group_missing_base_selects_every_lane(self):
        self.commit_file("docs/example.md", "docs")
        for base in (None, "f" * 40, "HEAD~1", "0" * 40):
            with self.subTest(base=base):
                event = self.queue_event()
                event["merge_group"]["base_sha"] = base
                result = PLAN.plan_from_event(self.root, event)
                self.assertEqual(result.lanes, PLAN.LaneSelection(True, True, True))

    def test_merge_group_rejects_wrong_head_action_or_branch(self):
        self.commit_file("docs/example.md", "docs")
        for key, value in (("head_sha", self.base), ("head_sha", "HEAD"),
                           ("base_ref", "refs/heads/other"), ("head_ref", "refs/heads/agent/example")):
            with self.subTest(key=key, value=value):
                event = self.queue_event()
                event["merge_group"][key] = value
                with self.assertRaises(PLAN.PlanError):
                    PLAN.plan_from_event(self.root, event)
        event = self.queue_event()
        event["action"] = "destroyed"
        with self.assertRaises(PLAN.PlanError):
            PLAN.plan_from_event(self.root, event)

    def test_merge_group_rejects_unrelated_base(self):
        head = self.commit_file("docs/example.md", "docs")
        self.git("checkout", "--orphan", "unrelated")
        other = self.commit_file("other.md", "other")
        self.git("checkout", "--detach", head)
        with self.assertRaisesRegex(PLAN.PlanError, "not an ancestor"):
            PLAN.plan_from_event(self.root, self.queue_event(base=other))

    def test_cli_dispatches_merge_group_event(self):
        self.commit_file("docs/example.md", "docs")
        event_path = self.root / "queue.json"
        event_path.write_text(json.dumps(self.queue_event()))
        with mock.patch("sys.stdout"):
            self.assertEqual(PLAN.main(["--repo-root", str(self.root), "--event", str(event_path)]), 0)

    def test_first_agent_push_uses_origin_main_instead_of_all_zero_before(self):
        self.git("switch", "-qc", "agent/docs")
        head = self.commit_file("docs/note.md", "docs\n")
        plan = PLAN.plan_from_push_event(
            self.root,
            self.event(before=PLAN.ZERO_OID, after=head, ref="refs/heads/agent/docs"),
        )
        self.assertEqual(plan.base_revision, self.base)
        self.assertEqual(plan.base_kind, "origin-main-merge-base")
        self.assertFalse(plan.lanes.swift)
        self.assertFalse(plan.lanes.app)
        self.assertFalse(plan.lanes.ds)

    def test_agent_plan_is_cumulative_against_main(self):
        self.git("switch", "-qc", "agent/package")
        first = self.commit_file(
            "apple/Packages/ArkDeckKit/Tests/ExampleTests.swift", "// test\n"
        )
        head = self.commit_file("docs/note.md", "docs\n")
        plan = PLAN.plan_from_push_event(
            self.root,
            self.event(before=first, after=head, ref="refs/heads/agent/package"),
        )
        self.assertTrue(plan.lanes.swift)
        self.assertFalse(plan.lanes.app)
        self.assertTrue(plan.lanes.ds)

    def main_plan(self, *, before: str, after: str, last_success: str | None):
        return PLAN.plan_from_push_event(
            self.root,
            self.event(before=before, after=after, ref="refs/heads/main"),
            last_success=last_success,
        )

    def test_main_push_after_a_green_run_plans_its_own_push(self):
        head = self.commit_file("docs/note.md", "docs\n")
        plan = self.main_plan(before=self.base, after=head, last_success=self.base)
        self.assertEqual(plan.base_revision, self.base)
        self.assertEqual(plan.base_kind, "main-last-success")
        self.assertFalse(plan.lanes.swift)
        self.assertFalse(plan.lanes.app)
        self.assertFalse(plan.lanes.ds)

    def test_main_push_covers_every_commit_since_the_last_green_run(self):
        # 2026-09-14: #1903's run waited behind #1904's and GitHub replaced it
        # with #1905's, one pending run per concurrency group. #1905's run then
        # planned 99dda729..6cf99fb6 and never looked at #1903's files. A red
        # run leaves the same hole; the last green commit closes both.
        source = "apple/Packages/ArkDeckKit/Sources/ArkDeckCore/Example.swift"
        unvalidated = self.commit_file(source, "// swift\n")
        head = self.commit_file("docs/note.md", "docs\n")
        own_push = PLAN.plan_between(
            self.root, base_revision=unvalidated, head_revision=head, use_merge_base=False
        )
        self.assertFalse(own_push.lanes.swift)
        plan = self.main_plan(before=unvalidated, after=head, last_success=self.base)
        self.assertEqual(plan.base_revision, self.base)
        self.assertEqual(plan.base_kind, "main-last-success")
        self.assertIn(source, plan.changed_files)
        self.assertTrue(plan.lanes.swift)
        self.assertTrue(plan.lanes.app)
        self.assertTrue(plan.lanes.ds)

    def test_main_push_without_a_usable_last_success_runs_every_lane(self):
        head = self.commit_file("docs/note.md", "docs\n")
        for last_success in (None, "", "HEAD", "main", self.base[:12], self.base.upper(),
                             "f" * 40):
            with self.subTest(last_success=last_success):
                plan = self.main_plan(before=self.base, after=head, last_success=last_success)
                self.assertEqual(plan.reason, "main-last-success-unavailable-fail-closed")
                self.assertTrue(plan.lanes.swift)
                self.assertTrue(plan.lanes.app)
                self.assertTrue(plan.lanes.ds)

    def test_main_last_success_must_precede_the_push(self):
        self.git("switch", "-qc", "side")
        elsewhere = self.commit_file("docs/side.md", "side\n")
        self.git("switch", "-q", "main")
        head = self.commit_file("docs/note.md", "docs\n")
        plan = self.main_plan(before=self.base, after=head, last_success=elsewhere)
        self.assertEqual(plan.reason, "main-last-success-not-behind-push-fail-closed")
        self.assertTrue(plan.lanes.swift)
        self.assertTrue(plan.lanes.app)
        self.assertTrue(plan.lanes.ds)

    def test_rerun_of_a_passed_main_commit_rechecks_its_own_push(self):
        head = self.commit_file("api/control/methods/doctor.json", "{}\n")
        plan = self.main_plan(before=self.base, after=head, last_success=head)
        self.assertEqual(plan.base_revision, self.base)
        self.assertEqual(plan.base_kind, "push-before")
        self.assertTrue(plan.lanes.swift)
        self.assertFalse(plan.lanes.app)

    def test_agent_dispatch_plans_as_the_branch_push(self):
        self.git("switch", "-qc", "agent/arkforge-rev")
        head = self.commit_file("apple/Packages/ArkDeckKit/Package.resolved", "{}\n")
        dispatch = {"ref": "refs/heads/agent/arkforge-rev", "inputs": None,
                    "workflow": ".github/workflows/swift-ci.yml"}
        push = self.event(before=PLAN.ZERO_OID, after=head, ref="refs/heads/agent/arkforge-rev")
        self.assertEqual(
            PLAN.plan_from_event(self.root, dispatch, last_success="f" * 40),
            PLAN.plan_from_push_event(self.root, push),
        )

    def test_dispatch_off_agent_branches_runs_every_lane(self):
        dispatch = {"ref": "refs/heads/main", "workflow": ".github/workflows/swift-ci.yml"}
        plan = PLAN.plan_from_event(self.root, dispatch, last_success=self.base)
        self.assertEqual(plan.reason, "dispatch-not-agent-branch-fail-closed")
        self.assertTrue(plan.lanes.compiled)

    def test_agent_push_ignores_the_main_last_success(self):
        self.git("switch", "-qc", "agent/docs")
        head = self.commit_file("docs/note.md", "docs\n")
        event = self.event(before=PLAN.ZERO_OID, after=head, ref="refs/heads/agent/docs")
        self.assertEqual(
            PLAN.plan_from_push_event(self.root, event, last_success=None),
            PLAN.plan_from_push_event(self.root, event, last_success="f" * 40),
        )

    def test_cli_hands_the_main_last_success_to_the_plan(self):
        head = self.commit_file("docs/note.md", "docs\n")
        event_path = self.root / "event.json"
        event_path.write_text(
            f'{{"before": "{self.base}", "after": "{head}", "ref": "refs/heads/main"}}',
            encoding="utf-8",
        )
        output = self.root / "github-output"
        arguments = ["--repo-root", str(self.root), "--event", str(event_path),
                     "--github-output", str(output)]
        with mock.patch("sys.stdout"):
            status = PLAN.main([*arguments, "--main-last-success", self.base])
        self.assertEqual(status, 0)
        values = dict(line.split("=", 1) for line in output.read_text(encoding="utf-8").splitlines())
        self.assertEqual(values["base"], self.base)
        self.assertEqual(values["base-kind"], "main-last-success")
        # The workflow passes an empty value off main and when the lookup fails.
        output.unlink()
        with mock.patch("sys.stdout"):
            self.assertEqual(PLAN.main([*arguments, "--main-last-success", ""]), 0)
        values = dict(line.split("=", 1) for line in output.read_text(encoding="utf-8").splitlines())
        self.assertEqual(values["reason"], "main-last-success-unavailable-fail-closed")
        with mock.patch("sys.stderr"):
            self.assertEqual(
                PLAN.main(["--repo-root", str(self.root), "--base-revision", self.base,
                           "--main-last-success", self.base]),
                1,
            )

    def test_missing_main_before_runs_every_lane(self):
        plan = PLAN.plan_from_push_event(
            self.root,
            self.event(before=PLAN.ZERO_OID, after=self.base, ref="refs/heads/main"),
        )
        self.assertTrue(plan.lanes.swift)
        self.assertTrue(plan.lanes.app)
        self.assertTrue(plan.lanes.ds)
        self.assertEqual(plan.reason, "main-before-unavailable-fail-closed")

    def test_missing_agent_main_runs_every_lane(self):
        self.git("update-ref", "-d", "refs/remotes/origin/main")
        self.git("switch", "-qc", "agent/docs")
        head = self.commit_file("docs/note.md", "docs\n")
        plan = PLAN.plan_from_push_event(
            self.root,
            self.event(before=PLAN.ZERO_OID, after=head, ref="refs/heads/agent/docs"),
        )
        self.assertTrue(plan.lanes.swift)
        self.assertTrue(plan.lanes.app)
        self.assertTrue(plan.lanes.ds)
        self.assertEqual(plan.reason, "base-unavailable-fail-closed")

    def test_removing_swift_source_still_selects_swift(self):
        self.git("switch", "-qc", "agent/remove-swift")
        source = "apple/Packages/ArkDeckKit/Sources/ArkDeckRuntime/Removed.swift"
        base = self.commit_file(source, "// Swift\n")
        self.git("rm", source)
        self.git("commit", "-qm", "remove Swift source")
        plan = PLAN.plan_between(
            self.root, base_revision=base, head_revision="HEAD", use_merge_base=False
        )
        self.assertIn(source, plan.changed_files)
        self.assertTrue(plan.lanes.swift)

    def test_cross_surface_rename_reports_removed_swift_path(self):
        self.git("switch", "-qc", "agent/rename")
        source = "apple/Packages/ArkDeckKit/Sources/ArkDeckCore/Old.swift"
        self.commit_file(source, "// source\n")
        self.git("update-ref", "refs/remotes/origin/main", "HEAD")
        base = self.oid("HEAD")
        (self.root / "docs").mkdir(exist_ok=True)
        self.git("mv", source, "docs/Old.swift")
        self.git("commit", "-qm", "move source")
        plan = PLAN.plan_between(
            self.root,
            base_revision=base,
            head_revision="HEAD",
            use_merge_base=False,
        )
        self.assertIn(source, plan.changed_files)
        self.assertTrue(plan.lanes.swift)
        self.assertTrue(plan.lanes.app)
        self.assertTrue(plan.lanes.ds)

    def test_event_head_must_match_checkout(self):
        with self.assertRaises(PLAN.PlanError):
            PLAN.plan_from_push_event(
                self.root,
                self.event(before=self.base, after="1" * 40, ref="refs/heads/main"),
            )

    def test_local_plan_includes_tracked_and_untracked_worktree_changes(self):
        (self.root / "apple" / "ArkDeckApp" / "App").mkdir(parents=True)
        (self.root / "apple" / "ArkDeckApp" / "App" / "New.swift").write_text(
            "// app\n", encoding="utf-8"
        )
        (self.root / "README.md").write_text("edited\n", encoding="utf-8")
        plan = PLAN.plan_between(
            self.root,
            base_revision=self.base,
            head_revision="HEAD",
            use_merge_base=False,
            include_worktree=True,
        )
        self.assertIn("apple/ArkDeckApp/App/New.swift", plan.changed_files)
        self.assertIn("README.md", plan.changed_files)
        self.assertFalse(plan.lanes.swift)
        self.assertTrue(plan.lanes.app)
        self.assertTrue(plan.lanes.ds)
        self.assertEqual(plan.reason, "classified-changed-files-and-worktree")


class CommandSelectionTests(unittest.TestCase):
    def plan(self, *, swift: bool, app: bool, ds: bool = False):
        return PLAN.CIPlan(
            lanes=PLAN.LaneSelection(swift=swift, app=app, ds=ds),
            base_revision="0" * 40,
            head_revision="1" * 40,
            base_kind="test",
            reason="test",
            changed_files=(),
        )

    def commands(self, plan) -> list[str]:
        with tempfile.TemporaryDirectory() as directory:
            selected = PLAN.local_commands(pathlib.Path(directory), plan)
        return [" ".join(command) for command in selected]

    def test_docs_plan_has_no_compiled_or_npm_command(self):
        flattened = "\n".join(self.commands(self.plan(swift=False, app=False)))
        self.assertIn("hack/check-sdd.sh", flattened)
        self.assertIn("hack/catalog_gen/generate.py --check", flattened)
        self.assertNotIn("run-test-lane.sh", flattened)
        self.assertNotIn("xcodebuild", flattened)
        self.assertNotIn("npm", flattened)

    def test_test_only_plan_runs_swift_but_not_app(self):
        flattened = "\n".join(self.commands(self.plan(swift=True, app=False)))
        self.assertIn("generate-clientkit-models.py --check", flattened)
        self.assertIn("test_generate_clientkit_models.py", flattened)
        self.assertIn("test_run_swiftpm.py", flattened)
        self.assertIn("test_build_macos_release.py", flattened)
        self.assertIn("run-test-lane.sh full", flattened)
        self.assertNotIn("xcodebuild", flattened)

    def test_app_plan_builds_for_testing(self):
        flattened = "\n".join(self.commands(self.plan(swift=False, app=True)))
        self.assertIn("hack/ci/test_run_xcodebuild.py", flattened)
        self.assertIn("sh hack/ci/run-xcodebuild.sh", flattened)

    def test_ds_plan_installs_exact_dependencies_before_testing(self):
        commands = self.commands(self.plan(swift=False, app=False, ds=True))
        install = commands.index("npm --prefix docs/design/arkdeck-ds ci")
        run = commands.index("npm --prefix docs/design/arkdeck-ds test")
        self.assertLess(install, run)
        flattened = "\n".join(commands)
        self.assertNotIn("run-test-lane.sh", flattened)
        self.assertNotIn("xcodebuild", flattened)

    def test_local_gate_propagates_command_failure(self):
        for command in (
            ("sh", "hack/check-sdd.sh"),
            (sys.executable, "hack/catalog_gen/generate.py", "--check"),
            ("sh", "apple/Packages/ArkDeckKit/Scripts/run-test-lane.sh", "full"),
            ("sh", "hack/ci/run-xcodebuild.sh"),
        ):
            with self.subTest(command=command):
                with mock.patch.object(PLAN, "local_commands", return_value=(command,)):
                    with mock.patch.object(
                        PLAN.subprocess,
                        "run",
                        side_effect=subprocess.CalledProcessError(1, command),
                    ):
                        with self.assertRaises(subprocess.CalledProcessError):
                            PLAN.run_local(
                                pathlib.Path("/example/ArkDeck"),
                                self.plan(swift=True, app=True),
                            )


if __name__ == "__main__":
    unittest.main()
