#!/usr/bin/env python3
"""Compute and optionally execute ArkDeck's path-aware local/hosted CI plan.

The planner deliberately lives outside GitHub Actions YAML so local validation
and hosted validation classify the same diff.  An unavailable comparison base
never means "nothing changed": it selects every lane instead.
"""

from __future__ import annotations

import argparse
import dataclasses
import json
import os
import pathlib
import shutil
import subprocess
import sys
from collections.abc import Mapping, Sequence


ZERO_OID = "0" * 40
DEFAULT_BRANCH = "main"
SWIFT_WORKFLOW = ".github/workflows/swift-ci.yml"
RELEASE_WORKFLOW = ".github/workflows/release-rc.yml"
PLANNER_PREFIX = "hack/ci/"
RELEASE_TEST_INPUT_PREFIXES = (
    "hack/release/",
    "apple/Packages/ArkDeckKit/Distribution/",
    "docs/release/",
    "apple/ArkDeck.xcodeproj/",
)
RELEASE_TEST_INPUT_FILES = frozenset({
    SWIFT_WORKFLOW,
    RELEASE_WORKFLOW,
    "hack/tests/test_agent_pr_workflow.py",
    "apple/Packages/ArkDeckKit/Package.swift",
})
SWIFT_LANE_INPUT_PREFIXES = (
    "apple/Packages/ArkDeckKit/",
    "api/",
    "catalog/",
    "hack/catalog_gen/",
    "hack/release/",
    "test/fixtures/",
)
APP_PACKAGE_TARGET_PREFIXES = (
    "apple/Packages/ArkDeckKit/Sources/ArkDeckClientKit/",
    "apple/Packages/ArkDeckKit/Sources/ArkDeckCore/",
    "apple/Packages/ArkDeckKit/Sources/ArkDeckTraceAdapter/",
)
# The interaction suite reads the prototype, audit and coverage inventory, plus
# the designInputs listed by that inventory. Acceptance records under
# docs/design/cross-platform and references do not affect those assertions.
# PR #1606 merged all-green from apple/ArkDeckApp/ alone while breaking two of them.
DS_INTERACTION_INPUT_PREFIXES = (
    "apple/ArkDeckApp/",
    "apple/ArkDeckAppUITests/",
    "apple/Packages/",
    "docs/design/arkdeck-ds/",
    ".design-sync/",
    "catalog/operations/",
)
DS_INTERACTION_INPUT_FILES = frozenset({
    "docs/design/prototype.html",
    "docs/design/implementation-coverage.json",
    "docs/design/implementation-audit-2026-08-27.md",
    "docs/design/arktrace-migration-spec.md",
    "docs/design/arktrace-real-device-verification-2026-08-24.md",
    "docs/design/arktrace-trace-streamer.md",
    "docs/design/arktrace-user-guide.en.md",
    "docs/design/arktrace-user-guide.md",
    "docs/design/design-agent-briefs.md",
    "docs/design/device-control-design.md",
    "docs/design/diagnostic-mode-design.md",
    "docs/design/macos-ux-interaction-spec.md",
    "docs/design/overview-redesign.html",
    "docs/design/overview-redesign.md",
    "docs/design/rockchip-read-domain.md",
    "docs/design/toolkit-device-control-design.md",
    "docs/design/viewer-ui-implementation-task.md",
    "docs/design/references/README.md",
    "docs/design/session-components.html",
    "apple/ArkDeck.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved",
})
DS_PACKAGE_DIR = "docs/design/arkdeck-ds"


class PlanError(RuntimeError):
    """The requested exact-head plan could not be computed safely."""


@dataclasses.dataclass(frozen=True)
class LaneSelection:
    swift: bool
    app: bool
    ds: bool

    @property
    def compiled(self) -> bool:
        return self.swift or self.app


@dataclasses.dataclass(frozen=True)
class CIPlan:
    lanes: LaneSelection
    base_revision: str | None
    head_revision: str
    base_kind: str
    reason: str
    changed_files: tuple[str, ...]

    def as_dict(self) -> dict[str, object]:
        return {
            "swift": self.lanes.swift,
            "app": self.lanes.app,
            "ds": self.lanes.ds,
            "release": selects_release_tests(self),
            "compiled": self.lanes.compiled,
            "baseRevision": self.base_revision,
            "headRevision": self.head_revision,
            "baseKind": self.base_kind,
            "reason": self.reason,
            "changedFileCount": len(self.changed_files),
            "changedFiles": list(self.changed_files),
        }


def selects_release_tests(plan: CIPlan) -> bool:
    """Run macOS release pipeline contract tests only when packaging inputs change,
    failing closed whenever the comparison base is unavailable."""
    if plan.base_revision is None:
        return True
    for raw_path in plan.changed_files:
        path = raw_path.replace("\\", "/")
        if (
            path in RELEASE_TEST_INPUT_FILES
            or path.startswith(PLANNER_PREFIX)
            or path.startswith(RELEASE_TEST_INPUT_PREFIXES)
        ):
            return True
    return False


def classify_paths(paths: Sequence[str]) -> LaneSelection:
    swift = False
    app = False
    ds = False
    for raw_path in paths:
        if not raw_path or "\x00" in raw_path:
            raise PlanError("changed paths must be non-empty and NUL-free")
        path = raw_path.replace("\\", "/")

        # A planner/workflow change validates every branch of the decision it
        # is changing.  This prevents a broken classifier from self-skipping.
        if path in (
            SWIFT_WORKFLOW,
            "hack/tests/test_agent_pr_workflow.py",
        ) or path.startswith(PLANNER_PREFIX):
            swift = True
            app = True
            ds = True
            continue

        if path.startswith(SWIFT_LANE_INPUT_PREFIXES) or path.startswith("Package."):
            swift = True

        if path.startswith(DS_INTERACTION_INPUT_PREFIXES) or path in DS_INTERACTION_INPUT_FILES:
            ds = True

        # The desktop app links a precise subset of ArkDeckKit production
        # targets. Package tests, the agent client, bootstrap registries and
        # fixtures do not affect that graph. Keeping those changes on the
        # Swift lane avoids a redundant app rebuild.
        package_source_affects_app = any(
            path.startswith(prefix) for prefix in APP_PACKAGE_TARGET_PREFIXES
        )
        if (
            path.startswith("apple/ArkDeckApp/")
            or path.startswith("apple/ArkDeckAppUITests/")
            or path.startswith("apple/ArkDeck.xcodeproj/")
            or package_source_affects_app
            or path == "apple/Packages/ArkDeckKit/Package.swift"
            or path == "apple/Packages/ArkDeckKit/Package.resolved"
            or path.startswith("Package.")
        ):
            app = True

    return LaneSelection(swift=swift, app=app, ds=ds)


def _git(
    repo_root: pathlib.Path,
    arguments: Sequence[str],
    *,
    check: bool = True,
) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["git", "-C", os.fspath(repo_root), *arguments],
        check=check,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )


def _git_bytes(
    repo_root: pathlib.Path,
    arguments: Sequence[str],
) -> subprocess.CompletedProcess[bytes]:
    return subprocess.run(
        ["git", "-C", os.fspath(repo_root), *arguments],
        check=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )


def _commit_oid(repo_root: pathlib.Path, revision: str) -> str | None:
    result = _git(
        repo_root,
        ["rev-parse", "--verify", "--end-of-options", f"{revision}^{{commit}}"],
        check=False,
    )
    if result.returncode != 0:
        return None
    value = result.stdout.strip()
    return value if len(value) == 40 else None


def _merge_base(repo_root: pathlib.Path, left: str, right: str) -> str | None:
    result = _git(repo_root, ["merge-base", "--", left, right], check=False)
    if result.returncode != 0:
        return None
    value = result.stdout.strip()
    return value if len(value) == 40 else None


def _changed_files(
    repo_root: pathlib.Path, base_revision: str, head_revision: str
) -> tuple[str, ...]:
    # --no-renames reports both sides of a cross-surface rename.  Otherwise a
    # Swift source moved into docs could be represented only by its new path
    # and incorrectly skip the compiled lane that lost the source.
    result = _git_bytes(
        repo_root,
        [
            "diff",
            "--name-only",
            "-z",
            "--no-renames",
            "--diff-filter=ACDMRTUXB",
            base_revision,
            head_revision,
            "--",
        ],
    )
    return tuple(os.fsdecode(value) for value in result.stdout.split(b"\x00") if value)


def _working_tree_files(repo_root: pathlib.Path) -> tuple[str, ...]:
    tracked = _git_bytes(
        repo_root,
        [
            "diff",
            "--name-only",
            "-z",
            "--no-renames",
            "--diff-filter=ACDMRTUXB",
            "HEAD",
            "--",
        ],
    )
    untracked = _git_bytes(
        repo_root,
        ["ls-files", "-z", "--others", "--exclude-standard"],
    )
    return tuple(
        sorted(
            {
                os.fsdecode(value)
                for value in (
                    *tracked.stdout.split(b"\x00"),
                    *untracked.stdout.split(b"\x00"),
                )
                if value
            }
        )
    )


def _all_lanes_plan(
    *, head_revision: str, base_kind: str, reason: str
) -> CIPlan:
    return CIPlan(
        lanes=LaneSelection(swift=True, app=True, ds=True),
        base_revision=None,
        head_revision=head_revision,
        base_kind=base_kind,
        reason=reason,
        changed_files=(),
    )


def plan_between(
    repo_root: pathlib.Path,
    *,
    base_revision: str,
    head_revision: str,
    use_merge_base: bool,
    include_worktree: bool = False,
    base_kind: str = "explicit",
) -> CIPlan:
    head_oid = _commit_oid(repo_root, head_revision)
    if head_oid is None:
        raise PlanError(f"head revision is not a commit: {head_revision}")
    base_oid = _commit_oid(repo_root, base_revision)
    if base_oid is None:
        return _all_lanes_plan(
            head_revision=head_oid,
            base_kind=base_kind,
            reason="base-unavailable-fail-closed",
        )
    if use_merge_base:
        merge_base = _merge_base(repo_root, base_oid, head_oid)
        if merge_base is None:
            return _all_lanes_plan(
                head_revision=head_oid,
                base_kind=base_kind,
                reason="merge-base-unavailable-fail-closed",
            )
        base_oid = merge_base
        base_kind = f"{base_kind}-merge-base"
    try:
        changed_files = _changed_files(repo_root, base_oid, head_oid)
        if include_worktree:
            changed_files = tuple(
                sorted({*changed_files, *_working_tree_files(repo_root)})
            )
    except subprocess.CalledProcessError:
        return _all_lanes_plan(
            head_revision=head_oid,
            base_kind=base_kind,
            reason="diff-unavailable-fail-closed",
        )
    return CIPlan(
        lanes=classify_paths(changed_files),
        base_revision=base_oid,
        head_revision=head_oid,
        base_kind=base_kind,
        reason=(
            "classified-changed-files-and-worktree"
            if include_worktree
            else "classified-changed-files"
        ),
        changed_files=changed_files,
    )


def _full_oid(value: str | None) -> str | None:
    """A full lowercase commit OID, the form the Actions API reports, or None."""
    if (
        value is None
        or len(value) != 40
        or not all(character in "0123456789abcdef" for character in value)
    ):
        return None
    return value


def _is_ancestor(repo_root: pathlib.Path, ancestor: str, descendant: str) -> bool:
    result = _git(
        repo_root,
        ["merge-base", "--is-ancestor", "--end-of-options", ancestor, descendant],
        check=False,
    )
    return result.returncode == 0


def plan_from_merge_group_event(
    repo_root: pathlib.Path, event: Mapping[str, object]
) -> CIPlan:
    """Validate the entire queued combination against its immutable event base.

    origin/main may already have advanced (or the temporary branch disappeared)
    by the time a runner starts. Neither changes the comparison for this run.
    """
    group = event.get("merge_group")
    if event.get("action") != "checks_requested" or not isinstance(group, dict):
        raise PlanError("expected a merge_group checks_requested event")
    head, base = group.get("head_sha"), group.get("base_sha")
    if not isinstance(head, str) or _full_oid(head) is None or head == ZERO_OID:
        raise PlanError("merge_group head_sha must be a full commit OID")
    if _commit_oid(repo_root, "HEAD") != head:
        raise PlanError("merge_group head_sha does not match the exact checked-out HEAD")
    if group.get("base_ref") != "refs/heads/main":
        raise PlanError("merge_group base_ref must be refs/heads/main")
    head_ref = group.get("head_ref")
    if not isinstance(head_ref, str) or not head_ref.startswith("refs/heads/gh-readonly-queue/main/"):
        raise PlanError("merge_group head_ref must belong to the main merge queue")
    if not isinstance(base, str) or _full_oid(base) is None or _commit_oid(repo_root, base) is None:
        return _all_lanes_plan(head_revision=head, base_kind="merge-group-base",
                               reason="merge-group-base-unavailable-fail-closed")
    if not _is_ancestor(repo_root, base, head):
        raise PlanError("merge_group base_sha is not an ancestor of head_sha")
    return plan_between(repo_root, base_revision=base, head_revision=head,
                        use_merge_base=False, base_kind="merge-group-base")


def plan_from_event(repo_root: pathlib.Path, event: Mapping[str, object], *,
                    last_success: str | None = None) -> CIPlan:
    if "merge_group" in event:
        return plan_from_merge_group_event(repo_root, event)
    # A workflow_dispatch payload names the workflow and has no before/after.
    if "workflow" in event and "after" not in event:
        return plan_from_dispatch_event(repo_root, event)
    return plan_from_push_event(repo_root, event, last_success=last_success)


def plan_from_dispatch_event(
    repo_root: pathlib.Path, event: Mapping[str, object]
) -> CIPlan:
    """Plan a dispatched run of the exact checkout at the dispatched ref's head."""
    ref = event.get("ref")
    head = _commit_oid(repo_root, "HEAD")
    if head is None:
        raise PlanError("dispatched run has no checked-out HEAD commit")
    if isinstance(ref, str) and ref.startswith("refs/heads/agent/"):
        return _agent_plan(repo_root, head)
    return _all_lanes_plan(
        head_revision=head,
        base_kind="workflow-dispatch",
        reason="dispatch-not-agent-branch-fail-closed",
    )


def _agent_plan(repo_root: pathlib.Path, head: str) -> CIPlan:
    # Every agent head is compared with its current main merge base.  This
    # handles the all-zero first-push before OID and prevents a later docs
    # commit from hiding an earlier still-present Swift change.
    return plan_between(
        repo_root,
        base_revision="refs/remotes/origin/main",
        head_revision=head,
        use_merge_base=True,
        base_kind="origin-main",
    )


def plan_from_push_event(
    repo_root: pathlib.Path,
    event: Mapping[str, object],
    *,
    last_success: str | None = None,
) -> CIPlan:
    ref = event.get("ref")
    after = event.get("after")
    before = event.get("before")
    if not isinstance(ref, str) or not ref.startswith("refs/heads/"):
        raise PlanError("push event ref must name a branch")
    if not isinstance(after, str) or len(after) != 40:
        raise PlanError("push event after must be a full commit OID")

    checked_out = _commit_oid(repo_root, "HEAD")
    if checked_out != after:
        raise PlanError(
            "push event after does not match the exact checked-out HEAD "
            f"({after} != {checked_out})"
        )

    branch = ref.removeprefix("refs/heads/")
    if branch == DEFAULT_BRANCH:
        if not isinstance(before, str) or before == ZERO_OID or len(before) != 40:
            return _all_lanes_plan(
                head_revision=after,
                base_kind="push-before",
                reason="main-before-unavailable-fail-closed",
            )
        candidate = _full_oid(last_success)
        validated = _commit_oid(repo_root, candidate) if candidate else None
        if validated is None:
            return _all_lanes_plan(
                head_revision=after,
                base_kind="main-last-success",
                reason="main-last-success-unavailable-fail-closed",
            )
        if validated == after:
            return plan_between(
                repo_root,
                base_revision=before,
                head_revision=after,
                use_merge_base=False,
                base_kind="push-before",
            )
        if not _is_ancestor(repo_root, validated, before):
            return _all_lanes_plan(
                head_revision=after,
                base_kind="main-last-success",
                reason="main-last-success-not-behind-push-fail-closed",
            )
        return plan_between(
            repo_root,
            base_revision=validated,
            head_revision=after,
            use_merge_base=False,
            base_kind="main-last-success",
        )

    if branch.startswith("agent/"):
        return _agent_plan(repo_root, after)

    return _all_lanes_plan(
        head_revision=after,
        base_kind="unsupported-branch",
        reason="unsupported-branch-fail-closed",
    )


def _append_github_output(path: pathlib.Path, plan: CIPlan) -> None:
    values = {
        "swift": str(plan.lanes.swift).lower(),
        "app": str(plan.lanes.app).lower(),
        "ds": str(plan.lanes.ds).lower(),
        "release": str(selects_release_tests(plan)).lower(),
        "compiled": str(plan.lanes.compiled).lower(),
        "base": plan.base_revision or "unavailable",
        "head": plan.head_revision,
        "base-kind": plan.base_kind,
        "reason": plan.reason,
        "changed-count": str(len(plan.changed_files)),
    }
    with path.open("a", encoding="utf-8", newline="\n") as output:
        for key, value in values.items():
            if "\n" in value or "\r" in value:
                raise PlanError(f"GitHub output value contains a newline: {key}")
            output.write(f"{key}={value}\n")


def _sdd_python(repo_root: pathlib.Path) -> str:
    explicit = os.environ.get("ARKDECK_PYTHON")
    if explicit:
        return explicit
    worktree = repo_root / ".venv-sdd" / "bin" / "python"
    if worktree.is_file() and os.access(worktree, os.X_OK):
        return os.fspath(worktree)
    common = _git(repo_root, ["rev-parse", "--git-common-dir"], check=False)
    if common.returncode == 0 and common.stdout.strip():
        common_path = pathlib.Path(common.stdout.strip())
        if not common_path.is_absolute():
            common_path = repo_root / common_path
        try:
            shared = common_path.resolve(strict=True).parent / ".venv-sdd" / "bin" / "python"
        except OSError:
            shared = pathlib.Path("/__arkdeck_missing_shared_python__")
        if shared.is_file() and os.access(shared, os.X_OK):
            return os.fspath(shared)
    fallback = shutil.which("python3")
    if fallback is None:
        raise PlanError("no Python interpreter available for SDD checks")
    return fallback


def local_commands(repo_root: pathlib.Path, plan: CIPlan) -> tuple[tuple[str, ...], ...]:
    python = _sdd_python(repo_root)
    commands: list[tuple[str, ...]] = [
        (python, "hack/ci/test_plan.py"),
        (python, "hack/ci/test_cache_scope.py"),
        (python, "hack/tests/test_agent_pr_workflow.py"),
        ("sh", "hack/check-sdd.sh"),
        (
            python,
            "-m",
            "unittest",
            "discover",
            "-s",
            "hack/catalog_gen",
            "-p",
            "test_*.py",
        ),
        (python, "hack/catalog_gen/generate.py", "--check"),
    ]
    if plan.lanes.ds:
        commands.extend(
            [
                ("npm", "--prefix", DS_PACKAGE_DIR, "ci"),
                ("npm", "--prefix", DS_PACKAGE_DIR, "test"),
            ]
        )
    if plan.lanes.swift:
        commands.extend(
            [
                (python, "apple/Packages/ArkDeckKit/Scripts/generate-clientkit-models.py", "--check"),
                (python, "apple/Packages/ArkDeckKit/Scripts/test_generate_clientkit_models.py"),
                (python, "apple/Packages/ArkDeckKit/Scripts/test_run_swiftpm.py"),
                (python, "hack/release/test_build_macos_release.py"),
                ("sh", "apple/Packages/ArkDeckKit/Scripts/run-test-lane.sh", "full"),
            ]
        )
    if plan.lanes.app:
        commands.extend(
            [
                (python, "hack/ci/test_run_xcodebuild.py"),
                ("sh", "hack/ci/run-xcodebuild.sh"),
            ]
        )
    return tuple(commands)


def run_local(repo_root: pathlib.Path, plan: CIPlan) -> None:
    for command in local_commands(repo_root, plan):
        print("+ " + " ".join(command), flush=True)
        subprocess.run(command, cwd=repo_root, check=True)


def _parse_arguments(argv: Sequence[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo-root", type=pathlib.Path, default=pathlib.Path.cwd())
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--event", type=pathlib.Path)
    source.add_argument("--base-revision")
    parser.add_argument("--head-revision", default="HEAD")
    parser.add_argument("--merge-base", action="store_true")
    parser.add_argument("--include-worktree", action="store_true")
    parser.add_argument("--github-output", type=pathlib.Path)
    parser.add_argument("--run-local", action="store_true")
    parser.add_argument("--main-last-success")
    return parser.parse_args(argv)


def main(argv: Sequence[str] | None = None) -> int:
    arguments = _parse_arguments(sys.argv[1:] if argv is None else argv)
    repo_root = arguments.repo_root.resolve()
    try:
        if arguments.event is not None:
            if arguments.include_worktree:
                raise PlanError("--include-worktree is not valid with --event")
            with arguments.event.open("r", encoding="utf-8") as stream:
                event = json.load(stream)
            if not isinstance(event, dict):
                raise PlanError("event root must be an object")
            plan = plan_from_event(
                repo_root, event, last_success=arguments.main_last_success or None
            )
        else:
            if arguments.main_last_success is not None:
                raise PlanError("--main-last-success is only valid with --event")
            plan = plan_between(
                repo_root,
                base_revision=arguments.base_revision,
                head_revision=arguments.head_revision,
                use_merge_base=arguments.merge_base,
                include_worktree=arguments.include_worktree,
            )
        if arguments.github_output is not None:
            _append_github_output(arguments.github_output, plan)
        print(json.dumps(plan.as_dict(), indent=2, sort_keys=True))
        if arguments.run_local:
            run_local(repo_root, plan)
    except (OSError, json.JSONDecodeError, PlanError, subprocess.CalledProcessError) as error:
        print(f"ci-plan: ERROR: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
