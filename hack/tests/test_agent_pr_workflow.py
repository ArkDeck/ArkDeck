#!/usr/bin/env python3
"""Closed contract for automatic Agent PR and compiled CI workflows.

The test parser intentionally accepts only the reviewed ``on.push.branches``
shape. It uses the Python standard library and performs no network, subprocess,
shell, or repository mutation.
"""

from __future__ import annotations

import json
import re
import unittest
from pathlib import Path


REPOSITORY_ROOT = Path(__file__).resolve().parents[2]
WORKFLOW_PATH = REPOSITORY_ROOT / ".github" / "workflows" / "agent-pr.yml"
SDD_WORKFLOW_PATH = REPOSITORY_ROOT / ".github" / "workflows" / "sdd-guard.yml"
SWIFT_WORKFLOW_PATH = REPOSITORY_ROOT / ".github" / "workflows" / "swift-ci.yml"
RELEASE_RC_WORKFLOW_PATH = REPOSITORY_ROOT / ".github" / "workflows" / "release-rc.yml"
SWIFTPM_CACHE_KEY = (
    "          key: ${{ steps.cache-scope.outputs.prefix }}-${{ runner.os }}-${{ runner.arch }}-xcode-27.0-mc1"
    "-image-${{ steps.runner-image.outputs.version }}"
    "-${{ hashFiles('apple/Packages/ArkDeckKit/Package.swift') }}-${{ github.sha }}\n"
)
EXPECTED_PATTERNS = ("agent/**", "!agent/host-loop/**")
EXPECTED_PUSH_FLOW = '    branches: [main, "agent/**"]'

TASK_ID_TEXT = r"TASK-[A-Z0-9]+-[A-Z0-9]+(?:-[A-Z0-9]+)*"
UUID4_TEXT = (
    r"[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-"
    r"[89ab][0-9a-f]{3}-[0-9a-f]{12}"
)
RESERVED_BRANCH_RE = re.compile(
    rf"\Aagent/host-loop/(?:"
    rf"tasks/(?P<task>{TASK_ID_TEXT})|"
    rf"leases/(?P<lease>{TASK_ID_TEXT})|"
    rf"probes/(?P<probe>{UUID4_TEXT})"
    rf")\Z"
)


class WorkflowContractError(ValueError):
    """The workflow event filter is outside the reviewed contract."""


def _indent(line: str) -> int:
    return len(line) - len(line.lstrip(" "))


def _meaningful_lines(text: str) -> list[tuple[int, str]]:
    if "\r" in text:
        raise WorkflowContractError("workflow must use LF line endings")
    if "\t" in text:
        raise WorkflowContractError("workflow indentation must not contain tabs")
    if "\x00" in text:
        raise WorkflowContractError("workflow must not contain NUL")

    result: list[tuple[int, str]] = []
    for number, line in enumerate(text.splitlines(), start=1):
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        if _indent(line) % 2:
            raise WorkflowContractError(
                f"line {number}: indentation must use two-space levels"
            )
        result.append((number, line))
    return result


def _closed_child_block(
    lines: list[tuple[int, str]],
    parent_index: int,
    parent_indent: int,
) -> tuple[int, int]:
    start = parent_index + 1
    end = len(lines)
    for index in range(start, len(lines)):
        indent = _indent(lines[index][1])
        if indent <= parent_indent:
            end = index
            break
    if start == end:
        number = lines[parent_index][0]
        raise WorkflowContractError(f"line {number}: mapping is empty")
    for number, line in lines[start:end]:
        if _indent(line) <= parent_indent:
            raise WorkflowContractError(f"line {number}: invalid child indentation")
    return start, end


def extract_push_branches(text: str) -> tuple[str, ...]:
    """Extract the one permitted ``on.push.branches`` block."""

    lines = _meaningful_lines(text)
    on_indexes = [
        index for index, (_, line) in enumerate(lines) if line == "on:"
    ]
    if len(on_indexes) != 1:
        raise WorkflowContractError(
            f"expected exactly one top-level on block, found {len(on_indexes)}"
        )

    on_index = on_indexes[0]
    on_start, on_end = _closed_child_block(lines, on_index, 0)
    event_indexes: list[int] = []
    for index in range(on_start, on_end):
        number, line = lines[index]
        if _indent(line) != 2:
            continue
        if line != "  push:":
            raise WorkflowContractError(
                f"line {number}: unknown or non-canonical event entry"
            )
        event_indexes.append(index)
    if len(event_indexes) != 1:
        raise WorkflowContractError(
            f"expected exactly one push event, found {len(event_indexes)}"
        )

    push_index = event_indexes[0]
    push_start, push_end = _closed_child_block(lines, push_index, 2)
    filter_indexes: list[int] = []
    for index in range(push_start, push_end):
        number, line = lines[index]
        if _indent(line) != 4:
            continue
        if line != "    branches:":
            raise WorkflowContractError(
                f"line {number}: unknown or non-canonical push filter"
            )
        filter_indexes.append(index)
    if len(filter_indexes) != 1:
        raise WorkflowContractError(
            f"expected exactly one branches filter, found {len(filter_indexes)}"
        )

    branches_index = filter_indexes[0]
    branches_start, branches_end = _closed_child_block(lines, branches_index, 4)
    item_re = re.compile(r'^      - ("(?:[^"\\]|\\.)*")$')
    patterns: list[str] = []
    for number, line in lines[branches_start:branches_end]:
        match = item_re.fullmatch(line)
        if match is None:
            raise WorkflowContractError(
                f"line {number}: branch pattern must be a double-quoted scalar"
            )
        try:
            value = json.loads(match.group(1))
        except json.JSONDecodeError as error:
            raise WorkflowContractError(
                f"line {number}: invalid quoted branch pattern"
            ) from error
        if not isinstance(value, str) or not value:
            raise WorkflowContractError(
                f"line {number}: branch pattern must be a non-empty string"
            )
        patterns.append(value)
    return tuple(patterns)


def validate_agent_pr_filter(text: str) -> tuple[str, ...]:
    patterns = extract_push_branches(text)
    if patterns != EXPECTED_PATTERNS:
        raise WorkflowContractError(
            "on.push.branches must equal the reviewed include/exclude sequence"
        )
    return patterns


def extract_event_names(text: str) -> tuple[str, ...]:
    lines = _meaningful_lines(text)
    on_indexes = [index for index, (_, line) in enumerate(lines) if line == "on:"]
    if len(on_indexes) != 1:
        raise WorkflowContractError(
            f"expected exactly one top-level on block, found {len(on_indexes)}"
        )
    start, end = _closed_child_block(lines, on_indexes[0], 0)
    event_re = re.compile(r"^  ([a-z_]+):$")
    events: list[str] = []
    for number, line in lines[start:end]:
        if _indent(line) != 2:
            continue
        match = event_re.fullmatch(line)
        if match is None:
            raise WorkflowContractError(f"line {number}: invalid event entry")
        events.append(match.group(1))
    return tuple(events)


def extract_pull_request_types(text: str) -> tuple[str, ...]:
    lines = _meaningful_lines(text)
    event_indexes = [
        index for index, (_, line) in enumerate(lines) if line == "  pull_request:"
    ]
    if len(event_indexes) != 1:
        raise WorkflowContractError(
            f"expected exactly one pull_request event, found {len(event_indexes)}"
        )
    start, end = _closed_child_block(lines, event_indexes[0], 2)
    entries = [
        (number, line)
        for number, line in lines[start:end]
        if _indent(line) == 4
    ]
    if len(entries) != 1:
        raise WorkflowContractError("pull_request event must contain exactly one types entry")
    number, line = entries[0]
    match = re.fullmatch(r"    types: \[([a-z_]+(?:, [a-z_]+)*)\]", line)
    if match is None:
        raise WorkflowContractError(f"line {number}: invalid pull_request types")
    return tuple(match.group(1).split(", "))


def extract_job_names(text: str) -> tuple[str, ...]:
    """Top-level job names in order; the jobs mapping must be canonical."""
    lines = _meaningful_lines(text)
    jobs_indexes = [index for index, (_, line) in enumerate(lines) if line == "jobs:"]
    if len(jobs_indexes) != 1:
        raise WorkflowContractError(
            f"expected exactly one top-level jobs block, found {len(jobs_indexes)}"
        )
    start, end = _closed_child_block(lines, jobs_indexes[0], 0)
    name_re = re.compile(r"^  ([a-z][a-z0-9-]*):$")
    names: list[str] = []
    for number, line in lines[start:end]:
        if _indent(line) != 2:
            continue
        match = name_re.fullmatch(line)
        if match is None:
            raise WorkflowContractError(f"line {number}: invalid job entry")
        names.append(match.group(1))
    return tuple(names)


def _job_block(text: str, job_name: str) -> str:
    raw_lines = text.splitlines()
    indexes = [
        index for index, line in enumerate(raw_lines) if line == f"  {job_name}:"
    ]
    if len(indexes) != 1:
        raise WorkflowContractError(
            f"expected exactly one {job_name} job, found {len(indexes)}"
        )
    start = indexes[0]
    end = len(raw_lines)
    for index in range(start + 1, len(raw_lines)):
        line = raw_lines[index]
        if line and not line.startswith(" ") and not line.startswith("#"):
            end = index
            break
        if line.startswith("  ") and not line.startswith("    ") and line.endswith(":"):
            end = index
            break
    return "\n".join(raw_lines[start:end]) + "\n"


def validate_automatic_check_contract(
    agent_text: str, sdd_text: str, swift_text: str
) -> None:
    validate_agent_pr_filter(agent_text)
    if agent_text.count("permissions: {}") != 1:
        raise WorkflowContractError("Agent PR must deny permissions at workflow scope")
    open_job = _job_block(agent_text, "open-pr")
    if extract_job_names(agent_text) != ("open-pr",):
        raise WorkflowContractError(
            "Agent PR must declare exactly one job, open-pr; the allowed-paths "
            "job was retired by CHG-2026-077"
        )
    linux_light_runner = "    runs-on: ${{ vars.ARKDECK_LINUX_LIGHT_RUNNER || 'ubuntu-latest' }}\n"
    required_open = (
        linux_light_runner,
        "    permissions:\n      contents: read\n      pull-requests: write\n",
        "    outputs:\n      pr-number: ${{ steps.validate.outputs.pr-number }}\n",
        "          fetch-depth: 0\n",
        "python3 hack/ci/agent_pr.py",
        '--repository "$GITHUB_REPOSITORY"',
        '--branch "$BRANCH"',
        '--head-sha "$HEAD_SHA"',
        '--github-output "$GITHUB_OUTPUT"',
    )
    for token in required_open:
        if token not in open_job:
            raise WorkflowContractError(f"open-pr job missing contract token: {token}")
    if "concurrency:\n  group: agent-pr-stacks\n  queue: max\n  cancel-in-progress: false\n" not in agent_text:
        raise WorkflowContractError("Agent PR metadata writes must retain every pending push")
    # The PR allowed-paths guard was retired by CHG-2026-077. Its names must
    # not come back into either workflow without this contract being rewritten
    # on purpose.
    for retired in (
        "check_pr_paths",
        "automation_config",
        "--preflight",
        "--infer-task",
        "--allow-bootstrap",
        "Scope-Extension",
    ):
        if retired in agent_text or retired in sdd_text:
            raise WorkflowContractError(f"retired path-guard token present: {retired}")
    if "  allowed-paths:\n" in sdd_text:
        raise WorkflowContractError("SDD Guard must not declare an allowed-paths job")
    if "python3 hack/tests/test_agent_pr_identity.py" not in _job_block(sdd_text, "guard"):
        raise WorkflowContractError(
            "SDD Guard must run the Agent PR identity helper contract tests"
        )

    capability_text = agent_text + sdd_text + swift_text
    forbidden = (
        "pull_request_target:",
        "secrets.",
        "secrets[",
        "id-token: write",
        "contents: write",
        "actions: write",
        "checks: write",
        "statuses: write",
        "workflows: write",
        "administration: write",
    )
    for token in forbidden:
        if token in capability_text:
            raise WorkflowContractError(f"forbidden workflow capability: {token}")

    if extract_event_names(sdd_text) != ("push", "merge_group", "pull_request", "workflow_dispatch"):
        raise WorkflowContractError(
            "SDD Guard event set must be push + merge_group + pull_request + workflow_dispatch"
        )
    if EXPECTED_PUSH_FLOW not in sdd_text:
        raise WorkflowContractError("SDD Guard push branches drifted")
    if extract_pull_request_types(sdd_text) != ("reopened", "edited"):
        raise WorkflowContractError(
            "SDD Guard pull_request types must be reopened + edited"
        )
    if extract_event_names(swift_text) != ("push", "merge_group", "workflow_dispatch"):
        raise WorkflowContractError("Swift CI must run on push + merge_group + workflow_dispatch")
    for text in (swift_text, sdd_text):
        if "  merge_group:\n    types: [checks_requested]\n" not in text:
            raise WorkflowContractError("required checks must handle merge_group checks_requested")
    if EXPECTED_PUSH_FLOW not in swift_text:
        raise WorkflowContractError("Swift CI push branches drifted")
    if "\n    paths:" in swift_text or "\n    paths-ignore:" in swift_text:
        raise WorkflowContractError(
            "Swift CI must report its stable check instead of skipping the workflow"
        )
    if (
        "concurrency:\n  group: swift-ci-${{ github.ref }}\n"
        "  cancel-in-progress: ${{ github.ref != 'refs/heads/main' }}\n"
    ) not in swift_text:
        raise WorkflowContractError(
            "Swift CI must cancel superseded branch runs and finish every main run"
        )
    if extract_job_names(swift_text) != ("plan", "swift-tests", "app-build", "swift"):
        raise WorkflowContractError(
            "Swift CI must declare exactly the macOS pure-Swift jobs: plan, swift-tests, app-build, swift"
        )

    plan_job = _job_block(swift_text, "plan")
    swift_tests_job = _job_block(swift_text, "swift-tests")
    app_build_job = _job_block(swift_text, "app-build")
    swift_aggregate_job = _job_block(swift_text, "swift")
    for job_name, job_block in (
        ("Swift test", swift_tests_job),
        ("App build", app_build_job),
    ):
        job_header, separator, _ = job_block.partition("    steps:\n")
        if not separator:
            raise WorkflowContractError(f"{job_name} job has no steps block")
        if "${{ runner." in job_header:
            raise WorkflowContractError(
                f"{job_name} job-level fields cannot use the step-only runner context"
            )
    aggregate_condition = (
        "  swift:\n"
        "    if: always() && (needs.plan.result != 'success' || needs.plan.outputs.compiled != 'false')\n"
    )
    if not swift_aggregate_job.startswith(aggregate_condition):
        raise WorkflowContractError("Swift gate may skip only a successful plan with no compiled lanes")
    if "continue-on-error:" in plan_job:
        raise WorkflowContractError("Planner and interaction failures must fail the required gate")
    if plan_job.count("        if: steps.paths.outputs.ds == 'true'\n") != 3:
        raise WorkflowContractError("Interaction setup, install and test must use the planner selection")
    guard_job = _job_block(sdd_text, "guard")
    for job in (plan_job, guard_job, swift_aggregate_job):
        if linux_light_runner not in job:
            raise WorkflowContractError("Lightweight checks must share the pool route and hosted default")
    if "run: node docs/design/arkdeck-ds/scripts/check-tokens.mjs" not in guard_job:
        raise WorkflowContractError("Token drift must fail the required guard on its existing runner")
    if "  ds-interactions:\n" in swift_text or "  ds-tokens:\n" in sdd_text:
        raise WorkflowContractError("Lightweight checks must reuse their parent runner")
    for job_name, job_block in (
        ("plan", plan_job),
        ("swift-tests", swift_tests_job),
        ("app-build", app_build_job),
        ("sdd-guard", guard_job),
    ):
        for required in (
            "ARKDECK_CI_SHA: ${{ github.sha }}",
            '"+${ARKDECK_CI_SHA}:refs/remotes/origin/ci"',
            'git checkout --detach refs/remotes/origin/ci',
            'test "$(git rev-parse HEAD)" = "$ARKDECK_CI_SHA"',
        ):
            if required not in job_block:
                raise WorkflowContractError(f"{job_name} must fetch and assert the event SHA: {required}")
        if "ARKDECK_CI_REF" in job_block:
            raise WorkflowContractError(f"{job_name} must not fetch a moving event ref")

    required_plan = (
        linux_light_runner,
        '"+refs/heads/main:refs/remotes/origin/main"',
        '"+${ARKDECK_CI_SHA}:refs/remotes/origin/ci"',
        "python3 hack/ci/test_plan.py",
        "python3 hack/ci/test_event_checkout.py",
        "python3 hack/ci/test_cache_scope.py",
        "python3 hack/tests/test_agent_pr_workflow.py",
        "python3 hack/release/release_version.py check",
        "python3 hack/ci/plan.py",
        '--event "$GITHUB_EVENT_PATH"',
        '--github-output "$GITHUB_OUTPUT"',
        "      release: ${{ steps.paths.outputs.release }}\n",
        "      compiled: ${{ steps.paths.outputs.compiled }}\n",
        # A main run plans from the newest main commit this workflow passed on.
        # Only a successful run counts: a red or replaced one leaves its
        # changes to the next run. The job may read runs and nothing more.
        "    permissions:\n      contents: read\n      actions: read\n",
        "      - name: Find the last main commit Swift CI passed on\n"
        "        id: last-success\n"
        "        if: github.ref == 'refs/heads/main'\n",
        "actions/workflows/swift-ci.yml/runs?branch=main&event=push&status=success&per_page=1",
        "ARKDECK_MAIN_LAST_SUCCESS: ${{ steps.last-success.outputs.oid }}",
        '--main-last-success "$ARKDECK_MAIN_LAST_SUCCESS"',
    )
    required_swift_tests = (
        "    needs: plan\n",
        "    if: needs.plan.outputs.swift == 'true'\n",
        "    runs-on: xcode-27\n",
        "DEVELOPER_DIR: /Applications/Xcode_27.0.app/Contents/Developer",
        "ARKDECK_SWIFTPM_CACHE_ROOT: ${{ runner.temp }}/arkdeck-swiftpm",
        "python3 apple/Packages/ArkDeckKit/Scripts/generate-clientkit-models.py --check",
        "python3 apple/Packages/ArkDeckKit/Scripts/test_generate_clientkit_models.py",
        "python3 apple/Packages/ArkDeckKit/Scripts/test_run_swiftpm.py",
        "        if: matrix.run-release-tests == 'true' && needs.plan.outputs.release == 'true'\n"
        "        run: python3 hack/release/test_build_macos_release.py\n",
        "          - shard: a-c\n"
        "            mode: --skip\n"
        "            pattern: ArkDeckContractTests\\.[D-Z]\n"
        '            primary: "false"\n'
        '            run-release-tests: "false"\n'
        "          - shard: d-h\n"
        "            mode: --filter\n"
        "            pattern: ArkDeckContractTests\\.[D-H]\n"
        '            primary: "false"\n'
        '            run-release-tests: "false"\n'
        "          - shard: i-o\n"
        "            mode: --filter\n"
        "            pattern: ArkDeckContractTests\\.[I-O]\n"
        '            primary: "true"\n'
        '            run-release-tests: "true"\n'
        "          - shard: p-z\n"
        "            mode: --filter\n"
        "            pattern: ArkDeckContractTests\\.[P-Z]\n"
        '            primary: "false"\n'
        '            run-release-tests: "false"\n',
        # The SwiftPM cache is keyed by runner image build: a C compile is
        # invalidated by SDK inputs that differ between image builds, so a
        # cross-image restore recompiles every C unit. Restore order is exact
        # inputs, newest same-image entry, then any same-toolchain entry, and
        # the version comes from a step because the runner exports it to the
        # process environment, not to the workflow env context.
        "      - name: Record the runner image build\n"
        "        id: runner-image\n",
        "printf 'version=%s\\n' \"${ImageVersion:-unknown}\" >> \"$GITHUB_OUTPUT\"",
        "actions/cache/restore@55cc8345863c7cc4c66a329aec7e433d2d1c52a9",
        SWIFTPM_CACHE_KEY,
        "          restore-keys: |\n"
        "            ${{ steps.cache-scope.outputs.prefix }}-${{ runner.os }}-${{ runner.arch }}-xcode-27.0-mc1-"
        "image-${{ steps.runner-image.outputs.version }}-"
        "${{ hashFiles('apple/Packages/ArkDeckKit/Package.swift') }}-\n"
        "            arkdeck-swiftpm-v2-${{ runner.os }}-${{ runner.arch }}-xcode-27.0-mc1-"
        "image-${{ steps.runner-image.outputs.version }}-"
        "${{ hashFiles('apple/Packages/ArkDeckKit/Package.swift') }}-\n"
        "            arkdeck-swiftpm-v2-${{ runner.os }}-${{ runner.arch }}-xcode-27.0-"
        "image-${{ steps.runner-image.outputs.version }}-"
        "${{ hashFiles('apple/Packages/ArkDeckKit/Package.swift') }}-\n"
        "            arkdeck-swiftpm-v2-${{ runner.os }}-${{ runner.arch }}-xcode-27.0-mc1-"
        "image-${{ steps.runner-image.outputs.version }}-\n"
        "            arkdeck-swiftpm-v2-${{ runner.os }}-${{ runner.arch }}-xcode-27.0-"
        "image-${{ steps.runner-image.outputs.version }}-\n"
        "            arkdeck-swiftpm-v2-${{ runner.os }}-${{ runner.arch }}-xcode-27.0-\n",
        "sh apple/Packages/ArkDeckKit/Scripts/run-swiftpm.sh",
        "--num-workers 4",
        '"$mode" "$pattern"',
        "        if: >-\n"
        "          success() &&\n"
        "          steps.cache-scope.outputs.can-save == 'true' &&\n"
        "          steps.swift-build-cache.outputs.cache-hit != 'true' &&\n",
        "actions/cache/save@55cc8345863c7cc4c66a329aec7e433d2d1c52a9",
    )
    required_app_build = (
        "    needs: plan\n",
        "    if: needs.plan.outputs.app == 'true'\n",
        "    runs-on: xcode-27\n",
        "ARKDECK_XCODE_CACHE_ROOT: ${{ runner.temp }}/arkdeck-xcode",
        "python3 hack/ci/test_run_xcodebuild.py",
        "      - name: Record the runner image build\n"
        "        id: runner-image\n",
        "actions/cache/restore@55cc8345863c7cc4c66a329aec7e433d2d1c52a9",
        "          restore-keys: |\n"
        "            ${{ steps.cache-scope.outputs.prefix }}-${{ runner.os }}-${{ runner.arch }}-xcode-27.0-"
        "image-${{ steps.runner-image.outputs.version }}-"
        "${{ hashFiles('apple/ArkDeck.xcodeproj/project.pbxproj', 'apple/Packages/ArkDeckKit/Package.swift', 'apple/Packages/ArkDeckKit/Package.resolved') }}-\n"
        "            arkdeck-xcode-v2-${{ runner.os }}-${{ runner.arch }}-xcode-27.0-"
        "image-${{ steps.runner-image.outputs.version }}-"
        "${{ hashFiles('apple/ArkDeck.xcodeproj/project.pbxproj', 'apple/Packages/ArkDeckKit/Package.swift', 'apple/Packages/ArkDeckKit/Package.resolved') }}-\n"
        "            arkdeck-xcode-v2-${{ runner.os }}-${{ runner.arch }}-xcode-27.0-"
        "${{ hashFiles('apple/ArkDeck.xcodeproj/project.pbxproj', 'apple/Packages/ArkDeckKit/Package.swift', 'apple/Packages/ArkDeckKit/Package.resolved') }}-\n"
        "            arkdeck-xcode-v2-${{ runner.os }}-${{ runner.arch }}-xcode-27.0-"
        "image-${{ steps.runner-image.outputs.version }}-\n"
        "            arkdeck-xcode-v2-${{ runner.os }}-${{ runner.arch }}-xcode-27.0-\n",
        "sh hack/ci/run-xcodebuild.sh",
        "        if: >-\n"
        "          success() &&\n"
        "          steps.cache-scope.outputs.can-save == 'true' &&\n"
        "          steps.app-build-cache.outputs.cache-hit != 'true' &&\n",
        "actions/cache/save@55cc8345863c7cc4c66a329aec7e433d2d1c52a9",
    )
    # npm ci is load-bearing: node_modules is not committed, and without the
    # install the interaction files that import esbuild/react die on
    # ERR_MODULE_NOT_FOUND while the node:-only files still pass — a
    # misleading partial pass, so the exact install is pinned before the run.
    required_ds = (
        "      - name: Install exact @arkdeck/ds dev dependencies\n"
        "        if: steps.paths.outputs.ds == 'true'\n",
        '      - name: "@arkdeck/ds interaction tests"\n'
        "        if: steps.paths.outputs.ds == 'true'\n",
        "        working-directory: docs/design/arkdeck-ds\n"
        "        run: npm ci\n",
        "        working-directory: docs/design/arkdeck-ds\n"
        "        run: npm test\n",
    )
    required_aggregate = (
        "    needs: [plan, swift-tests, app-build]\n",
        "PLAN_RESULT: ${{ needs.plan.result }}",
        "SWIFT_SELECTED: ${{ needs.plan.outputs.swift }}",
        "SWIFT_RESULT: ${{ needs.swift-tests.result }}",
        "APP_SELECTED: ${{ needs.plan.outputs.app }}",
        "APP_RESULT: ${{ needs.app-build.result }}",
        'test "$PLAN_RESULT" = success',
        '          if [ "$SWIFT_SELECTED" = true ]; then\n'
        '            test "$SWIFT_RESULT" = success\n'
        '          else\n'
        '            test "$SWIFT_RESULT" = skipped\n'
        '          fi\n',
        '          if [ "$APP_SELECTED" = true ]; then\n'
        '            test "$APP_RESULT" = success\n'
        '          else\n'
        '            test "$APP_RESULT" = skipped\n'
        '          fi\n',
    )
    for token in required_plan:
        if token not in plan_job:
            raise WorkflowContractError(f"Swift plan job missing contract token: {token}")
    if plan_job.index("        id: last-success\n") > plan_job.index("        id: paths\n"):
        raise WorkflowContractError(
            "Swift plan job must look up the last main success before it plans"
        )
    for token in required_swift_tests:
        if token not in swift_tests_job:
            raise WorkflowContractError(
                f"Swift test job missing contract token: {token}"
            )
    for kind, block in (("swiftpm", swift_tests_job), ("xcode", app_build_job)):
        expected = f'run: python3 hack/ci/cache_scope.py --kind {kind} --github-output "$GITHUB_OUTPUT"'
        if expected not in block or block.index(expected) > block.index("actions/cache/restore@"):
            raise WorkflowContractError("build caches must choose their scope before restoring")
        if block.count("          key: ${{ steps.cache-scope.outputs.prefix }}-") != 2:
            raise WorkflowContractError("build cache restore/save must share a scoped key")
        for _, step_body in _steps(block):
            if "actions/cache/save@" in step_body and "steps.cache-scope.outputs.can-save == 'true' &&" not in step_body:
                raise WorkflowContractError("every cache save step must be gated by cache-scope can-save")
    if swift_tests_job.count(SWIFTPM_CACHE_KEY) != 2:
        raise WorkflowContractError(
            "Swift test job must restore and save the SwiftPM cache under one exact key"
        )
    if swift_tests_job.index("        id: runner-image\n") > swift_tests_job.index(
        "        id: swift-build-cache\n"
    ):
        raise WorkflowContractError(
            "Swift test job must record the runner image build before restoring the cache"
        )
    for token in required_app_build:
        if token not in app_build_job:
            raise WorkflowContractError(
                f"App build job missing contract token: {token}"
            )
    for token in required_ds:
        if token not in plan_job:
            raise WorkflowContractError(
                f"ds interaction job missing contract token: {token}"
            )
    if plan_job.index("run: npm ci") > plan_job.index("run: npm test"):
        raise WorkflowContractError(
            "ds interaction job must install exact dependencies before testing"
        )
    if plan_job.index("        id: paths\n") > plan_job.index("run: npm ci"):
        raise WorkflowContractError("Planner must select interaction tests before installing them")
    for token in required_aggregate:
        if token not in swift_aggregate_job:
            raise WorkflowContractError(
                f"Swift aggregate job missing contract token: {token}"
            )


def validate_cache_retention_contract(text: str) -> None:
    if extract_event_names(text) != ("workflow_run",):
        raise WorkflowContractError("Cache deletion must be triggered only after a completed workflow")
    if extract_job_names(text) != ("retain-swift",):
        raise WorkflowContractError("Cache retention must have one trusted maintenance job")
    for token in (
        "    workflows: [Swift CI]\n", "    types: [completed]\n",
        "permissions:\n  contents: read\n",
        "      github.event.workflow_run.conclusion == 'success' &&\n",
        "      github.event.workflow_run.event == 'push' &&\n",
        "      (github.event.workflow_run.head_branch == 'main' ||\n"
        "        startsWith(github.event.workflow_run.head_branch, 'agent/')) &&\n",
        "      github.event.workflow_run.head_repository.full_name == github.repository\n",
        "    permissions:\n      contents: read\n      actions: write\n",
        "          ARKDECK_CI_SHA: ${{ github.sha }}\n",
        '          git fetch --no-tags origin "$ARKDECK_CI_SHA"\n',
        '          test "$(git rev-parse HEAD)" = "$ARKDECK_CI_SHA"\n',
        "        run: python3 hack/ci/retain-swift-caches.py --apply\n",
    ):
        if token not in text:
            raise WorkflowContractError(f"Cache retention missing trust boundary: {token}")
    if text.count("actions: write") != 1 or "contents: write" in text:
        raise WorkflowContractError("Only the trusted maintenance job may delete caches")


RELEASE_RC_SECRETS = (
    "ARKDECK_DEVELOPER_ID_P12_BASE64",
    "ARKDECK_DEVELOPER_ID_P12_PASSWORD",
    "ARKDECK_CLI_PROVISIONING_PROFILE_BASE64",
    "ARKDECK_DAEMON_PROVISIONING_PROFILE_BASE64",
    "ARKDECK_NOTARY_API_KEY_P8_BASE64",
    "ARKDECK_NOTARY_API_KEY_ID",
    "ARKDECK_NOTARY_API_ISSUER_ID",
)
RELEASE_RC_INSTALL_STEP = "Install release credentials"
RELEASE_RC_BUILD_STEP = "Build the signed and notarized release candidate"
RELEASE_RC_CLEANUP_STEP = "Remove release credentials"
RELEASE_RC_UPLOAD_STEP = "Keep the release candidate"
RELEASE_RC_BUILDS_ONLY_NEW = "steps.existing.outputs.exists == 'false'"


def _steps(job_text: str) -> list[tuple[str, str]]:
    """(name, text) of each step of a job block, in order; every step is named."""
    lines = job_text.splitlines(keepends=True)
    steps_index = [index for index, line in enumerate(lines) if line == "    steps:\n"]
    if len(steps_index) != 1:
        raise WorkflowContractError("job must have exactly one steps list")
    steps: list[tuple[str, list[str]]] = []
    for line in lines[steps_index[0] + 1:]:
        if line.startswith("      - "):
            match = re.fullmatch(r"      - name: (.+)\n", line)
            if match is None:
                raise WorkflowContractError(f"every step must start with its name: {line!r}")
            steps.append((match.group(1), [line]))
        elif steps:
            steps[-1][1].append(line)
    return [(name, "".join(body)) for name, body in steps]


def validate_release_rc_contract(text: str) -> None:
    """The signed release candidate: main only, credentials in one job.

    The workflow never runs code that has not merged: its only triggers are a
    push to main that changes the release version and a dispatch refused off
    main. Its secrets live in the `release` environment and reach two steps of
    its one job (the credential install and the build); the step after the
    build removes the temporary keychain and credential files whatever
    happened, before anything is uploaded.
    """

    meaningful = "".join(line + "\n" for _, line in _meaningful_lines(text))
    if extract_event_names(text) != ("push", "workflow_dispatch"):
        raise WorkflowContractError(
            "the release candidate runs on a push to main or a dispatch, never on PR code"
        )
    for event in ("pull_request", "pull_request_target", "workflow_run", "workflow_call"):
        if event in meaningful:
            raise WorkflowContractError(f"the release candidate must not run on {event}")
    if (
        "  push:\n"
        "    branches: [main]\n"
        "    paths:\n"
        "      - hack/release/release-version.json\n"
        "  workflow_dispatch:\n"
    ) not in meaningful:
        raise WorkflowContractError(
            "the release candidate is built when release-version.json changes on main"
        )
    if "permissions:\n  contents: read\n" not in text or re.search(r": write\b", meaningful):
        raise WorkflowContractError("the release candidate workflow must not write to the repository")
    if "concurrency:\n  group: release-rc\n  cancel-in-progress: false\n" not in text:
        raise WorkflowContractError("release candidates must run one at a time and never be cancelled")
    if extract_job_names(text) != ("release-rc",):
        raise WorkflowContractError("the release candidate is one job")
    job = _job_block(text, "release-rc")
    for token in ("    runs-on: xcode-27\n", "    environment: release\n"):
        if token not in job:
            raise WorkflowContractError(f"the release job must carry: {token.strip()}")
    if re.search(r"\bset -[a-z]*x", meaningful) or "set -o xtrace" in meaningful:
        raise WorkflowContractError("the release workflow must never trace its commands")

    steps = _steps(job)
    names = [name for name, _ in steps]
    for name in (RELEASE_RC_INSTALL_STEP, RELEASE_RC_BUILD_STEP, RELEASE_RC_CLEANUP_STEP,
                 RELEASE_RC_UPLOAD_STEP):
        if names.count(name) != 1:
            raise WorkflowContractError(f"the release job must have exactly one step: {name}")
    body = dict(steps)
    first_name, first = steps[0]
    if (
        first_name != "Require protected main"
        or '          if [ "$GITHUB_REF" != refs/heads/main ]; then\n' not in first
        or "            exit 1\n" not in first
        or "        if:" in first
    ):
        raise WorkflowContractError("the release job must first refuse any ref but main")

    referenced = re.findall(r"\$\{\{\s*secrets\.([A-Za-z0-9_]+)\s*\}\}", text)
    if sorted(referenced) != sorted(RELEASE_RC_SECRETS) or "secrets:" in meaningful:
        raise WorkflowContractError(
            "the release job must reference exactly its seven secrets, each once"
        )
    allowed = {RELEASE_RC_INSTALL_STEP, RELEASE_RC_BUILD_STEP}
    for name, step in steps:
        if "secrets." in step and name not in allowed:
            raise WorkflowContractError(f"release secrets must not reach the step: {name}")
    outside = text.replace(body[RELEASE_RC_INSTALL_STEP], "").replace(body[RELEASE_RC_BUILD_STEP], "")
    if "secrets." in outside:
        raise WorkflowContractError("release secrets must be scoped to their two steps")

    install = body[RELEASE_RC_INSTALL_STEP]
    for token in (
        "          umask 077\n",
        "          keychain_password=$(openssl rand -hex 32)\n",
        '          echo "::add-mask::$keychain_password"\n',
        "-T /usr/bin/codesign",
        "security set-key-partition-list",
        '          rm -f "$credentials/developer-id.p12"\n',
        '          security list-keychains -d user -s "${search_list[@]}"\n',
    ):
        if token not in install:
            raise WorkflowContractError(f"credential install must carry: {token.strip()}")
    if install.index("::add-mask::$keychain_password") > install.index("security create-keychain"):
        raise WorkflowContractError("the keychain password must be masked before it is used")
    # A secret is only ever piped into base64 and on into a file.
    for line in install.splitlines():
        if re.search(r"\b(echo|printf)\b", line) and re.search(r"\$\{?ARKDECK_[A-Z0-9_]+", line):
            if not re.fullmatch(
                r"          printf '%s' \"\$ARKDECK_[A-Z0-9_]+_BASE64\" \| base64 --decode > \"\$credentials/[a-z.0-9-]+\"",
                line,
            ):
                raise WorkflowContractError(f"credential install must not print a secret: {line.strip()}")
    build = body[RELEASE_RC_BUILD_STEP]
    if "python3 hack/release/build_macos_release.py release" not in build or "--arkforge-checkout" not in build:
        raise WorkflowContractError("the release job must build through build_macos_release.py release")

    cleanup = body[RELEASE_RC_CLEANUP_STEP]
    for token in (
        "        if: always()\n",
        '            security delete-keychain "$keychain" || status=1\n',
        '          rm -rf "$credentials" || status=1\n',
    ):
        if token not in cleanup:
            raise WorkflowContractError(f"credential cleanup must carry: {token.strip()}")
    install_at, build_at = names.index(RELEASE_RC_INSTALL_STEP), names.index(RELEASE_RC_BUILD_STEP)
    cleanup_at, upload_at = names.index(RELEASE_RC_CLEANUP_STEP), names.index(RELEASE_RC_UPLOAD_STEP)
    if not install_at < build_at < cleanup_at < upload_at or cleanup_at != build_at + 1:
        raise WorkflowContractError(
            "credential cleanup must follow the build directly and precede the upload"
        )
    for name, step in steps[names.index("Skip a release candidate that already exists") + 1:]:
        if name != RELEASE_RC_CLEANUP_STEP and RELEASE_RC_BUILDS_ONLY_NEW not in step:
            raise WorkflowContractError(f"an existing release candidate must not be rebuilt: {name}")
    upload = body[RELEASE_RC_UPLOAD_STEP]
    for token in (
        "        uses: actions/upload-artifact@043fb46d1a93c77aae656e7c1c64a875d1fc6a0a",
        "          name: ${{ steps.version.outputs.artifact }}\n",
        "          if-no-files-found: error\n",
    ):
        if token not in upload:
            raise WorkflowContractError(f"the release candidate upload must carry: {token.strip()}")
    _validate_release_rc_caches(steps, install_at, cleanup_at)


RELEASE_RC_CACHE_ACTIONS = {
    "actions/cache/restore@55cc8345863c7cc4c66a329aec7e433d2d1c52a9": "restore",
    "actions/cache/save@55cc8345863c7cc4c66a329aec7e433d2d1c52a9": "save",
}
# Nothing the credential install writes, nothing signed and nothing built by
# xcodebuild may be cached: only SwiftPM source clones.
RELEASE_RC_UNCACHEABLE = (
    "arkdeck-release-credentials", "keychain", ".p12", ".p8", "provisionprofile",
    "${{ runner.temp }}/rc", "DerivedData", "xcarchive", "export", "CompilationCache",
)
RELEASE_RC_CACHE_SAVE_CONDITION = (
    "        if: >-\n"
    "          success() &&\n"
    "          github.ref == 'refs/heads/main' &&\n"
    "          steps.existing.outputs.exists == 'false' &&\n"
)


def _cache_paths(step: str) -> tuple[str, ...]:
    lines = step.splitlines()
    for index, line in enumerate(lines):
        if line == "          path: |":
            block = []
            for item in lines[index + 1:]:
                if not item.startswith("            "):
                    break
                block.append(item.strip())
            return tuple(block) or ("",)
        if line.startswith("          path: "):
            return (line.removeprefix("          path: ").strip(),)
    raise WorkflowContractError("a release cache step must name its path")


def _validate_release_rc_caches(steps: list[tuple[str, str]], install_at: int, cleanup_at: int) -> None:
    """Build caches restore before any credential exists and are saved only
    after the credentials are removed, from a successful main run that built
    an RC; neither kind touches a secret, the credential files, the keychain
    or a signed or xcodebuild-built product."""

    restored: set[tuple[str, ...]] = set()
    saved: list[tuple[str, tuple[str, ...]]] = []
    for index, (name, step) in enumerate(steps):
        if "actions/cache" not in step:
            continue
        uses = re.search(r"^        uses: (\S+)", step, re.MULTILINE)
        kind = RELEASE_RC_CACHE_ACTIONS.get(uses.group(1) if uses else "")
        if kind is None:
            raise WorkflowContractError(
                f"release caches use the pinned actions/cache/restore or actions/cache/save only: {name}"
            )
        if "secrets." in step or "\n        env:" in step:
            raise WorkflowContractError(f"a release cache step takes no secret and no environment: {name}")
        paths = _cache_paths(step)
        for path in paths:
            if not path or any(token.lower() in path.lower() for token in RELEASE_RC_UNCACHEABLE):
                raise WorkflowContractError(f"a release cache must not hold {path!r}: {name}")
        if kind == "restore":
            if index > install_at:
                raise WorkflowContractError(f"release caches are restored before the credentials: {name}")
            if RELEASE_RC_BUILDS_ONLY_NEW not in step:
                raise WorkflowContractError(f"an existing release candidate restores no cache: {name}")
            restored.add(paths)
        else:
            if index < cleanup_at:
                raise WorkflowContractError(
                    f"release caches are saved only after the credentials are removed: {name}"
                )
            if RELEASE_RC_CACHE_SAVE_CONDITION not in step:
                raise WorkflowContractError(
                    f"release caches are saved only from a successful main run that built an RC: {name}"
                )
            saved.append((name, paths))
    for name, paths in saved:
        if paths not in restored:
            raise WorkflowContractError(f"a release cache saves only what it restored: {name}")


def _glob_regex(pattern: str) -> re.Pattern[str]:
    pieces = [r"\A"]
    index = 0
    while index < len(pattern):
        character = pattern[index]
        if (
            character == "*"
            and index + 1 < len(pattern)
            and pattern[index + 1] == "*"
        ):
            pieces.append(".*")
            index += 2
            continue
        if character == "*":
            pieces.append("[^/]*")
        elif character == "?":
            pieces.append("[^/]")
        else:
            pieces.append(re.escape(character))
        index += 1
    pieces.append(r"\Z")
    return re.compile("".join(pieces))


def branch_dispatches(patterns: tuple[str, ...], branch: str) -> bool:
    """Evaluate ordered positive/negative branch patterns."""

    if not patterns or not any(not item.startswith("!") for item in patterns):
        raise WorkflowContractError("ordered branch patterns need a positive pattern")
    included = False
    for pattern in patterns:
        negative = pattern.startswith("!")
        candidate = pattern[1:] if negative else pattern
        if not candidate:
            raise WorkflowContractError("empty branch pattern")
        if _glob_regex(candidate).fullmatch(branch):
            included = not negative
    return included


def reserved_family(branch: str) -> str | None:
    match = RESERVED_BRANCH_RE.fullmatch(branch)
    if match is None:
        return None
    for family in ("task", "lease", "probe"):
        if match.group(family) is not None:
            return family
    raise AssertionError("reserved branch matched without a family")


def _workflow(on_block: str) -> str:
    return (
        "name: fixture\n"
        f"{on_block.rstrip()}\n"
        "permissions:\n"
        "  contents: read\n"
        "jobs:\n"
        "  open-pr:\n"
        "    runs-on: ubuntu-latest\n"
    )


VALID_ON_BLOCK = """\
on:
  push:
    branches:
      - "agent/**"
      - "!agent/host-loop/**"
"""


class AgentPrWorkflowContractTests(unittest.TestCase):
    def test_repository_filter_is_exact(self) -> None:
        text = WORKFLOW_PATH.read_text(encoding="utf-8")
        self.assertEqual(validate_agent_pr_filter(text), EXPECTED_PATTERNS)

    def test_repository_automatic_check_contract_is_exact(self) -> None:
        validate_automatic_check_contract(
            WORKFLOW_PATH.read_text(encoding="utf-8"),
            SDD_WORKFLOW_PATH.read_text(encoding="utf-8"),
            SWIFT_WORKFLOW_PATH.read_text(encoding="utf-8"),
        )

    def test_retired_cross_platform_workflows_stay_absent(self) -> None:
        workflows_dir = REPOSITORY_ROOT / ".github" / "workflows"
        for retired in (
            "rust-ci.yml",
            "rust-perf.yml",
            "windows-rc.yml",
            "linux-runner-pool-smoke.yml",
            "arkforge-pin-bump.yml",
        ):
            self.assertFalse((workflows_dir / retired).exists(), retired)
        for path in sorted(workflows_dir.glob("*.yml")):
            text = path.read_text(encoding="utf-8")
            with self.subTest(workflow=path.name):
                self.assertIsNone(
                    re.search(r"\b(cargo|rustc|rustup)\b|ARKTRACE_RUST_XCFRAMEWORK", text),
                    f"retired toolchain token found in {path.name}",
                )

    def test_background_macos_lanes_share_one_slot_without_dropping_pending_jobs(self) -> None:
        expected = (
            "    concurrency:\n"
            "      group: arkdeck-macos-background\n"
            "      cancel-in-progress: false\n"
            "      queue: max\n"
        )
        workflow = (REPOSITORY_ROOT / ".github/workflows/swift-slow-lanes.yml").read_text()
        self.assertEqual(extract_event_names(workflow), ("schedule", "workflow_dispatch"))
        self.assertIn(expected, _job_block(workflow, "ui-tests"))
        self.assertEqual(workflow.count("group: arkdeck-macos-background"), 1)
        self.assertNotIn("group: arkdeck-macos-background", SWIFT_WORKFLOW_PATH.read_text())

    def test_cache_deletion_never_runs_pr_code_or_receives_broader_write_authority(self) -> None:
        text = (REPOSITORY_ROOT / ".github/workflows/ci-cache-retention.yml").read_text()
        validate_cache_retention_contract(text)
        for before, after in (
            ("  workflow_run:", "  pull_request:"),
            ("github.event.workflow_run.head_branch == 'main'", "github.event.workflow_run.head_branch != ''"),
            ("github.event.workflow_run.head_repository.full_name == github.repository", "true"),
            ("github.event.workflow_run.conclusion == 'success'", "true"),
            ("ARKDECK_CI_SHA: ${{ github.sha }}", "ARKDECK_CI_SHA: ${{ github.event.workflow_run.head_sha }}"),
            ("contents: read", "contents: write"),
        ):
            changed = text.replace(before, after)
            self.assertNotEqual(changed, text)
            with self.assertRaises(WorkflowContractError):
                validate_cache_retention_contract(changed)

    def test_release_candidate_keeps_its_credentials_to_main_and_one_job(self) -> None:
        text = RELEASE_RC_WORKFLOW_PATH.read_text(encoding="utf-8")
        validate_release_rc_contract(text)
        install_env = "          ARKDECK_NOTARY_API_KEY_P8_BASE64: ${{ secrets.ARKDECK_NOTARY_API_KEY_P8_BASE64 }}\n"
        cleanup_start = text.index("      - name: Remove release credentials\n")
        upload_start = text.index("      - name: Keep the release candidate\n")
        summary_start = text.index("      - name: Release candidate summary\n")
        cleanup = text[cleanup_start:upload_start]
        upload = text[upload_start:summary_start]
        mutations = {
            "pull_request trigger": text.replace(
                "  workflow_dispatch:\n", "  workflow_dispatch:\n  pull_request:\n    branches: [main]\n"),
            "pull_request_target trigger": text.replace(
                "  workflow_dispatch:\n", "  workflow_dispatch:\n  pull_request_target:\n"),
            "any branch": text.replace("    branches: [main]\n", '    branches: [main, "agent/**"]\n'),
            "no version path": text.replace("      - hack/release/release-version.json\n", "      - hack/**\n"),
            "no environment": text.replace("    environment: release\n", ""),
            "another environment": text.replace("    environment: release\n", "    environment: staging\n"),
            "no main check": text.replace(
                '          if [ "$GITHUB_REF" != refs/heads/main ]; then\n', "          if false; then\n"),
            "cancellable": text.replace("  cancel-in-progress: false\n", "  cancel-in-progress: true\n"),
            "write permission": text.replace("permissions:\n  contents: read\n", "permissions:\n  contents: write\n"),
            "cleanup on success only": text.replace(
                "      - name: Remove release credentials\n        if: always()\n",
                "      - name: Remove release credentials\n        if: success()\n"),
            "cleanup keeps the keychain": text.replace(
                '            security delete-keychain "$keychain" || status=1\n', "            :\n"),
            "cleanup after the upload": text[:cleanup_start] + upload + cleanup + text[summary_start:],
            "secret in the job env": text.replace(
                "      DEVELOPER_DIR: /Applications/Xcode_27.0.app/Contents/Developer\n",
                "      DEVELOPER_DIR: /Applications/Xcode_27.0.app/Contents/Developer\n"
                "      ARKDECK_NOTARY_API_KEY_ID: ${{ secrets.ARKDECK_NOTARY_API_KEY_ID }}\n"),
            "secret in the ArkForge checkout": text.replace(
                "      - name: Check out ArkForge at the pinned revision\n",
                "      - name: Check out ArkForge at the pinned revision\n        env:\n"
                "          KEY: ${{ secrets.ARKDECK_NOTARY_API_KEY_P8_BASE64 }}\n"),
            "an eighth secret": text.replace(
                install_env, install_env + "          OTHER: ${{ secrets.OTHER_SECRET }}\n"),
            "unmasked keychain password": text.replace(
                '          echo "::add-mask::$keychain_password"\n', ""),
            "traced credential install": text.replace(
                "          set -euo pipefail\n          umask 077\n",
                "          set -euxo pipefail\n          umask 077\n"),
            "printed secret": text.replace(
                "          umask 077\n", '          umask 077\n          echo "$ARKDECK_DEVELOPER_ID_P12_PASSWORD"\n'),
            ".p12 kept": text.replace('          rm -f "$credentials/developer-id.p12"\n', ""),
            "rebuilds an existing RC": text.replace(
                "      - name: Build the signed and notarized release candidate\n"
                "        if: steps.existing.outputs.exists == 'false'\n",
                "      - name: Build the signed and notarized release candidate\n"),
            "upload of nothing passes": text.replace(
                "          if-no-files-found: error\n", "          if-no-files-found: warn\n"),
        }
        # Build caches: restored before the credentials, saved after they are
        # removed and only from a successful main run, never holding a
        # credential, a keychain, a signed or an xcodebuild-built product.
        swiftpm_start = text.index("      - name: Restore the SwiftPM clones\n")
        install_start = text.index("      - name: Install release credentials\n")
        build_start = text.index("      - name: Build the signed and notarized release candidate\n")
        swiftpm_restore = text[swiftpm_start:install_start]
        save_start = text.index("      - name: Save the SwiftPM clones\n")
        swiftpm_save = text[save_start:]
        swiftpm_path = "          path: ${{ runner.temp }}/arkdeck-swiftpm/SourcePackages\n"
        restore_uses = "        uses: actions/cache/restore@55cc8345863c7cc4c66a329aec7e433d2d1c52a9"
        mutations.update({
            "cache restored after the credentials": (
                text[:swiftpm_start] + text[install_start:build_start] + swiftpm_restore + text[build_start:]),
            "cache saved before the credentials are removed": (
                text[:cleanup_start] + swiftpm_save.rstrip("\n") + "\n\n" + text[cleanup_start:save_start]),
            "cache saved off main": text.replace("          github.ref == 'refs/heads/main' &&\n", "", 1),
            "cache saved after a failure": text.replace(
                "        if: >-\n          success() &&\n", "        if: >-\n          always() &&\n", 1),
            "cache saved for an existing RC": text.replace(
                "          github.ref == 'refs/heads/main' &&\n          steps.existing.outputs.exists == 'false' &&\n",
                "          github.ref == 'refs/heads/main' &&\n", 1),
            "credentials cached": text.replace(
                swiftpm_path, "          path: ${{ runner.temp }}/arkdeck-release-credentials\n"),
            "keychain cached": text.replace(
                swiftpm_path,
                "          path: |\n"
                "            ${{ runner.temp }}/arkdeck-swiftpm/SourcePackages\n"
                "            ~/Library/Keychains\n"),
            "release candidate cached": text.replace(swiftpm_path, "          path: ${{ runner.temp }}/rc\n"),
            "DerivedData cached": text.replace(
                swiftpm_path, "          path: ${{ runner.temp }}/arkdeck-swiftpm/DerivedData\n"),
            "save of a path never restored": text[:save_start] + swiftpm_save.replace(
                swiftpm_path, "          path: ${{ runner.temp }}/arkdeck-swiftpm\n"),
            "combined cache action": text.replace(
                restore_uses, "        uses: actions/cache@55cc8345863c7cc4c66a329aec7e433d2d1c52a9", 1),
            "unpinned cache action": text.replace(restore_uses, "        uses: actions/cache/restore@v6", 1),
            "secret in a cache step": text.replace(
                swiftpm_restore,
                swiftpm_restore.replace(
                    "        continue-on-error: true\n",
                    "        continue-on-error: true\n        env:\n"
                    "          KEY: ${{ secrets.ARKDECK_NOTARY_API_KEY_ID }}\n")),
        })
        for case, mutated in mutations.items():
            with self.subTest(case):
                self.assertNotEqual(mutated, text)
                with self.assertRaises(WorkflowContractError):
                    validate_release_rc_contract(mutated)
        # No other workflow names the release environment or its secrets.
        for path in sorted((REPOSITORY_ROOT / ".github/workflows").glob("*.yml")):
            if path == RELEASE_RC_WORKFLOW_PATH:
                continue
            other = path.read_text(encoding="utf-8")
            with self.subTest(workflow=path.name):
                self.assertNotIn("environment: release", other)
                for secret in RELEASE_RC_SECRETS:
                    self.assertNotIn(secret, other)

    def test_automatic_check_contract_rejects_permission_event_and_dependency_drift(
        self,
    ) -> None:
        agent = WORKFLOW_PATH.read_text(encoding="utf-8")
        sdd = SDD_WORKFLOW_PATH.read_text(encoding="utf-8")
        swift = SWIFT_WORKFLOW_PATH.read_text(encoding="utf-8")
        cases = (
            (
                "second job",
                agent + "  allowed-paths:\n    needs: open-pr\n    runs-on: ubuntu-latest\n",
                sdd,
                swift,
            ),
            (
                "open-pr without write",
                agent.replace(
                    "      pull-requests: write\n", "      pull-requests: read\n"
                ),
                sdd,
                swift,
            ),
            (
                "retired guard script",
                agent.replace(
                    "python3 hack/ci/agent_pr.py",
                    "python hack/check_pr_paths.py",
                ),
                sdd,
                swift,
            ),
            (
                "retired job in SDD Guard",
                agent,
                sdd + "  allowed-paths:\n    runs-on: ubuntu-latest\n",
                swift,
            ),
            (
                "identity tests dropped from guard",
                agent,
                sdd.replace(
                    "        run: python3 hack/tests/test_agent_pr_identity.py\n", ""
                ),
                swift,
            ),
            (
                "event SHA dropped",
                agent.replace('--head-sha "$HEAD_SHA"', '--head-sha HEAD'),
                sdd,
                swift,
            ),
            (
                "secret in agent workflow",
                agent + "      TOKEN: ${{ secrets.PR_TOKEN }}\n",
                sdd,
                swift,
            ),
            (
                "secret in swift workflow",
                agent,
                sdd,
                swift + "      TOKEN: ${{ secrets.ARKFORGE_DEPLOY_KEY }}\n",
            ),
            (
                "bot opened",
                agent,
                sdd.replace(
                    "types: [reopened, edited]",
                    "types: [opened, synchronize, reopened, edited]",
                ),
                swift,
            ),
            (
                "swift pull request",
                agent,
                sdd,
                swift.replace(
                    '  push:\n    branches: [main, "agent/**"]\n',
                    '  push:\n    branches: [main, "agent/**"]\n  pull_request:\n',
                ),
            ),
            (
                "workflow paths filter",
                agent,
                sdd,
                swift.replace(
                    '    branches: [main, "agent/**"]\n',
                    '    branches: [main, "agent/**"]\n    paths:\n      - "Packages/**"\n',
                ),
            ),
            (
                "unstable SwiftPM invocation",
                agent,
                sdd,
                swift.replace(
                    "sh apple/Packages/ArkDeckKit/Scripts/run-swiftpm.sh",
                    "swift --package-path apple/Packages/ArkDeckKit",
                ),
            ),
            (
                "missing macOS release contract tests",
                agent,
                sdd,
                swift.replace(
                    "        run: python3 hack/release/test_build_macos_release.py\n",
                    "        run: true\n",
                ),
            ),
            (
                "missing app build",
                agent,
                sdd,
                swift.replace(
                    "        run: sh hack/ci/run-xcodebuild.sh\n",
                    "        run: true # app build missing\n",
                ),
            ),
            (
                "ds lane not gated on plan",
                agent,
                sdd,
                swift.replace(
                    "        if: steps.paths.outputs.ds == 'true'\n",
                    "",
                ),
            ),
            (
                "lightweight skip ignores failed plan",
                agent,
                sdd,
                swift.replace("needs.plan.result != 'success' || ", ""),
            ),
            (
                "planner swallows interaction failure",
                agent,
                sdd,
                swift.replace("        run: npm test\n", "        continue-on-error: true\n        run: npm test\n"),
            ),
            (
                "required guard drops token drift check",
                agent,
                sdd.replace("        run: node docs/design/arkdeck-ds/scripts/check-tokens.mjs\n", ""),
                swift,
            ),
            (
                "ds install skipped",
                agent,
                sdd,
                swift.replace(
                    "        run: npm ci\n",
                    "        run: true # install skipped\n",
                ),
            ),
            (
                "aggregator ignores planner or interaction failure",
                agent,
                sdd,
                swift.replace(
                    '          test "$PLAN_RESULT" = success\n',
                    "            true\n",
                ),
            ),
            (
                "aggregator ignores Swift failure",
                agent,
                sdd,
                swift.replace('            test "$SWIFT_RESULT" = success\n', "            true\n"),
            ),
            (
                "aggregator ignores unexpectedly skipped Swift lane",
                agent,
                sdd,
                swift.replace('            test "$SWIFT_RESULT" = skipped\n', "            true\n"),
            ),
            (
                "aggregator ignores App failure",
                agent,
                sdd,
                swift.replace('            test "$APP_RESULT" = success\n', "            true\n"),
            ),
            (
                "aggregator ignores unexpectedly skipped App lane",
                agent,
                sdd,
                swift.replace('            test "$APP_RESULT" = skipped\n', "            true\n"),
            ),
            (
                "missing stable aggregator",
                agent,
                sdd,
                swift.replace(
                    "  swift:\n    if: always()",
                    "  swift:\n    if: success()",
                    1,
                ),
            ),
            (
                "runner context at job scope",
                agent,
                sdd,
                swift.replace(
                    "      DEVELOPER_DIR: /Applications/Xcode_27.0.app/Contents/Developer\n",
                    "      DEVELOPER_DIR: /Applications/Xcode_27.0.app/Contents/Developer\n"
                    "      INVALID_JOB_CACHE: ${{ runner.temp }}/invalid\n",
                    1,
                ),
            ),
            (
                "missing SwiftPM toolchain fallback",
                agent,
                sdd,
                swift.replace(
                    "            arkdeck-swiftpm-v2-${{ runner.os }}-${{ runner.arch }}-xcode-27.0-\n",
                    "",
                ),
            ),
            (
                "superseded main run cancelled",
                agent,
                sdd,
                swift.replace(
                    "  cancel-in-progress: ${{ github.ref != 'refs/heads/main' }}\n",
                    "  cancel-in-progress: true\n",
                ),
            ),
            (
                "a red main run counted as validated",
                agent,
                sdd,
                swift.replace("&status=success&", "&status=completed&"),
            ),
            (
                "main planned from its own push alone",
                agent,
                sdd,
                swift.replace('          --main-last-success "$ARKDECK_MAIN_LAST_SUCCESS"\n', ""),
            ),
            (
                "plan job cannot read runs",
                agent,
                sdd,
                swift.replace(
                    "      contents: read\n      actions: read\n", "      contents: read\n"
                ),
            ),
            (
                "SwiftPM cache not keyed by runner image build",
                agent,
                sdd,
                swift.replace("-image-${{ steps.runner-image.outputs.version }}", ""),
            ),
            (
                "SwiftPM cache saved under a different key than restored",
                agent,
                sdd,
                swift.replace(
                    "-image-${{ steps.runner-image.outputs.version }}-${{ hashFiles('apple/Packages/ArkDeckKit/Package.swift') }}-${{ github.sha }}",
                    "-image-${{ steps.runner-image.outputs.version }}-${{ hashFiles('apple/Packages/ArkDeckKit/Package.swift') }}-${{ github.ref }}",
                    1,
                ),
            ),
            (
                "runner image build recorded after the cache restore",
                agent,
                sdd,
                swift.replace(
                    "        id: runner-image\n", "        id: runner-image-late\n"
                ).replace(
                    "        id: swift-build-cache\n",
                    "        id: swift-build-cache\n      - id: runner-image\n        run: true\n",
                ),
            ),
            (
                "missing Xcode toolchain fallback",
                agent,
                sdd,
                swift.replace(
                    "            arkdeck-xcode-v2-${{ runner.os }}-${{ runner.arch }}-xcode-27.0-\n",
                    "",
                ),
            ),
            (
                "unscoped cache write",
                agent,
                sdd,
                swift.replace(
                    "          steps.cache-scope.outputs.can-save == 'true' &&\n",
                    "          true &&\n",
                    1,
                ),
            ),
        )
        for label, agent_case, sdd_case, swift_case in cases:
            with self.subTest(label=label):
                with self.assertRaises(WorkflowContractError):
                    validate_automatic_check_contract(
                        agent_case, sdd_case, swift_case
                    )

    def test_dispatch_matrix(self) -> None:
        dispatched = (
            "agent/hlr-002a-bootstrap-partition-r2",
            "agent/task-hlr-003",
            "agent/hlr-002a-control/123e4567-e89b-42d3-a456-426614174000",
            "agent/host-loop",
            "agent/host-loopx/tasks/TASK-HLR-003",
            "agent/host-loops/tasks/TASK-HLR-003",
        )
        excluded = (
            "agent/host-loop/tasks/TASK-HLR-003",
            "agent/host-loop/leases/TASK-HLR-003",
            "agent/host-loop/probes/123e4567-e89b-42d3-a456-426614174000",
            "agent/host-loop/tasks/",
            "agent/host-loop/tasks/TASK-HLR-003/extra",
            "agent/host-loop/Tasks/TASK-HLR-003",
            r"agent/host-loop/tasks/TASK-HLR-003\extra",
            "agent/host-loop/tasks/..",
        )
        ignored = ("main", "feature/example", "Agent/host-loop/tasks/TASK-HLR-003")

        for branch in dispatched:
            with self.subTest(branch=branch):
                self.assertTrue(branch_dispatches(EXPECTED_PATTERNS, branch))
        for branch in excluded + ignored:
            with self.subTest(branch=branch):
                self.assertFalse(branch_dispatches(EXPECTED_PATTERNS, branch))

    def test_ordered_evaluator_honors_reinclude(self) -> None:
        patterns = (
            "agent/**",
            "!agent/host-loop/**",
            "agent/host-loop/probes/**",
        )
        self.assertFalse(
            branch_dispatches(patterns, "agent/host-loop/tasks/TASK-HLR-003")
        )
        self.assertTrue(
            branch_dispatches(
                patterns,
                "agent/host-loop/probes/123e4567-e89b-42d3-a456-426614174000",
            )
        )

    def test_reserved_positive_matrix(self) -> None:
        branches = {
            "agent/host-loop/tasks/TASK-HLR-002A": "task",
            "agent/host-loop/tasks/TASK-AF-014-REMEDIATION": "task",
            "agent/host-loop/leases/TASK-HLR-003": "lease",
            "agent/host-loop/probes/123e4567-e89b-42d3-a456-426614174000": "probe",
        }
        for branch, expected in branches.items():
            with self.subTest(branch=branch):
                self.assertEqual(reserved_family(branch), expected)

    def test_reserved_negative_matrix(self) -> None:
        branches = (
            "agent/host-loop/tasks",
            "agent/host-loop/tasks/",
            "agent/host-loop/tasks/TASK-HLR-003/extra",
            "agent/host-loop/tasks/task-hlr-003",
            "agent/host-loop/tasks/TASK-HLR",
            "agent/host-loop/tasks/TASK-HLR-003.",
            "agent/host-loop/tasks/TASK-HLR-003%2Fextra",
            r"agent/host-loop/tasks/TASK-HLR-003\extra",
            "agent/host-loop/tasks/..",
            "agent/host-loop/Tasks/TASK-HLR-003",
            "agent/host-loop/lease/TASK-HLR-003",
            "agent/host-loopx/tasks/TASK-HLR-003",
            "agent/host-loops/tasks/TASK-HLR-003",
            "refs/heads/agent/host-loop/tasks/TASK-HLR-003",
            "agent/host-loop/probes/123e4567-e89b-12d3-a456-426614174000",
            "agent/host-loop/probes/123E4567-E89B-42D3-A456-426614174000",
            "agent/host-loop/probes/123e4567-e89b-42d3-c456-426614174000",
            "agent/host-loop/probes/123e4567-e89b-42d3-a456-426614174000/extra",
            "agent/host-loop/probes/123e4567-e89b-42d3-a456-42661417400",
        )
        for branch in branches:
            with self.subTest(branch=branch):
                self.assertIsNone(reserved_family(branch))

    def test_parser_rejects_noncanonical_shapes(self) -> None:
        invalid = {
            "missing on": """\
push:
  branches:
    - "agent/**"
    - "!agent/host-loop/**"
""",
            "inline on": 'on: {"push": {"branches": ["agent/**"]}}\n',
            "duplicate on": VALID_ON_BLOCK + VALID_ON_BLOCK,
            "unknown event": VALID_ON_BLOCK + "  pull_request:\n",
            "duplicate push": VALID_ON_BLOCK + "  push:\n",
            "flow list": """\
on:
  push:
    branches: ["agent/**", "!agent/host-loop/**"]
""",
            "branches ignore": """\
on:
  push:
    branches-ignore:
      - "agent/host-loop/**"
""",
            "extra filter": VALID_ON_BLOCK + '    paths:\n      - "**"\n',
            "alias": """\
on:
  push:
    branches: *agent-branches
""",
            "unquoted": """\
on:
  push:
    branches:
      - agent/**
      - !agent/host-loop/**
""",
            "reversed": """\
on:
  push:
    branches:
      - "!agent/host-loop/**"
      - "agent/**"
""",
            "missing positive": """\
on:
  push:
    branches:
      - "!agent/host-loop/**"
""",
            "missing negative": """\
on:
  push:
    branches:
      - "agent/**"
""",
            "extra reinclude": VALID_ON_BLOCK
            + '      - "agent/host-loop/probes/**"\n',
            "job if substitute": """\
on:
  push:
    branches:
      - "agent/**"
jobs:
  open-pr:
    if: ${{ !startsWith(github.ref_name, 'agent/host-loop/') }}
""",
        }
        for name, on_block in invalid.items():
            with self.subTest(name=name):
                with self.assertRaises(WorkflowContractError):
                    validate_agent_pr_filter(_workflow(on_block))

        for malformed_text in (
            VALID_ON_BLOCK.replace("  push:", "\tpush:"),
            VALID_ON_BLOCK.replace("\n", "\r\n"),
        ):
            with self.assertRaises(WorkflowContractError):
                validate_agent_pr_filter(_workflow(malformed_text))


if __name__ == "__main__":
    unittest.main(verbosity=2)
