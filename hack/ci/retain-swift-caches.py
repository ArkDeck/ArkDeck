#!/usr/bin/env python3
"""Retain budgeted main and candidate SwiftPM and Xcode build caches.

Active agent/* candidate caches retain one newest entry per (branch, kind,
runner image) within a 5.0 GB candidate budget, and caches for deleted/merged
agent/* branches are removed immediately. Trusted main v2 caches retain one
newest entry per (kind, runner image) within a 4.2 GB main budget so total
repository cache usage stays strictly below GitHub's 10 GB quota without LRU
evicting active baselines. Deletion runs only from the protected-main workflow.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess

CANDIDATE_BUDGET_BYTES = 5_000_000_000
MAIN_BUDGET_BYTES = 4_200_000_000
CANDIDATE_KEY = re.compile(
    r"arkdeck-(?P<kind>swiftpm|xcode)-candidate-v1-(?P<branch>[0-9a-f]{64})-"
    r"(?:Linux|macOS)-(?:X64|ARM64)-xcode-27\.0-"
    r"(?:mc[0-9]+-)?(?P<image>image-[A-Za-z0-9._]+-)?[0-9a-f]{64}-[0-9a-f]{40}\Z"
)
MAIN_KEY = re.compile(
    r"arkdeck-(?P<kind>swiftpm|xcode)-v2-"
    r"(?:Linux|macOS)-(?:X64|ARM64)-xcode-27\.0-"
    r"(?:mc[0-9]+-)?(?P<image>image-[A-Za-z0-9._]+-)?[0-9a-f]{64}-[0-9a-f]{40}\Z"
)


def active_agent_branch_refs(repository: str) -> set[str] | None:
    """Return live refs/heads/agent/* on origin, or None if unreachable."""
    result = subprocess.run(
        [
            "git",
            "ls-remote",
            "--heads",
            f"https://github.com/{repository}.git",
            "refs/heads/agent/*",
        ],
        text=True,
        capture_output=True,
        check=False,
    )
    if result.returncode != 0:
        return None
    refs: set[str] = set()
    for line in result.stdout.splitlines():
        parts = line.split("\t", 1)
        if len(parts) == 2 and parts[1].startswith("refs/heads/agent/"):
            refs.add(parts[1].strip())
    return refs


def candidate_removals(
    entries: list[dict],
    *,
    active_agent_refs: set[str] | None = None,
) -> list[dict]:
    """Select superseded/deleted-branch candidate caches and superseded main v2 caches."""
    remove = []
    kept_candidates, kept_main = set(), set()
    remaining_candidates = CANDIDATE_BUDGET_BYTES
    remaining_main = MAIN_BUDGET_BYTES
    for entry in sorted(entries, key=lambda x: (x["created_at"], x["id"]), reverse=True):
        ref, version = entry["ref"], entry.get("version")
        size = entry.get("size_in_bytes")
        if not version or not isinstance(size, int) or size < 0:
            continue
        candidate_match = CANDIDATE_KEY.fullmatch(entry["key"])
        if candidate_match and ref.startswith("refs/heads/agent/"):
            if candidate_match["branch"] != hashlib.sha256(ref.encode()).hexdigest():
                continue
            if active_agent_refs is not None and ref not in active_agent_refs:
                remove.append(entry)
                continue
            group = (ref, candidate_match["kind"], candidate_match["image"] or "", version)
            if group in kept_candidates or size > remaining_candidates:
                remove.append(entry)
            else:
                kept_candidates.add(group)
                remaining_candidates -= size
            continue
        main_match = MAIN_KEY.fullmatch(entry["key"])
        if main_match and ref == "refs/heads/main":
            group = (main_match["kind"], main_match["image"] or "", version)
            if group in kept_main or size > remaining_main:
                remove.append(entry)
            else:
                kept_main.add(group)
                remaining_main -= size
    return remove


def trusted_event(event: dict, repository: str, *, allow_agent: bool = False) -> bool:
    run = event.get("workflow_run", {})
    branch = run.get("head_branch", "")
    return (
        event.get("repository", {}).get("full_name") == repository
        and run.get("head_repository", {}).get("full_name") == repository
        and (branch == "main" or (allow_agent and branch.startswith("agent/")))
        and run.get("event") == "push"
        and run.get("path") == ".github/workflows/swift-ci.yml"
        and run.get("conclusion") == "success"
    )


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apply", action="store_true")
    args = parser.parse_args()
    repository = os.environ["GITHUB_REPOSITORY"]
    if args.apply:
        event = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text())
        if os.environ.get("GITHUB_EVENT_NAME") != "workflow_run" or not trusted_event(
            event, repository, allow_agent=True
        ):
            raise ValueError(
                "cache deletion requires a successful same-repository main/agent push CI event"
            )
    data = subprocess.check_output(
        [
            "gh",
            "api",
            "--paginate",
            "--slurp",
            f"repos/{repository}/actions/caches?per_page=100",
        ],
        text=True,
    )
    entries = [entry for page in json.loads(data) for entry in page["actions_caches"]]
    live_agent_refs = active_agent_branch_refs(repository)
    selected = candidate_removals(entries, active_agent_refs=live_agent_refs)
    print(
        json.dumps(
            {
                "apply": args.apply,
                "remove": [
                    {key: entry[key] for key in ("id", "key", "version", "size_in_bytes")}
                    for entry in selected
                ],
            },
            indent=2,
        ),
        flush=True,
    )
    if args.apply:
        for entry in selected:
            subprocess.run(
                ["gh", "api", "--method", "DELETE", f"repos/{repository}/actions/caches/{entry['id']}"],
                check=True,
            )


if __name__ == "__main__":
    main()
