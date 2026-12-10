#!/usr/bin/env python3
"""Retain budgeted candidate SwiftPM and Xcode build caches.

Candidate SwiftPM/Xcode caches retain one entry per branch/format within a
strict 6 GB budget so paired SwiftPM (~1.0 GB) and Xcode (~0.8 GB) branch
caches survive across stacked PRs without evicting trusted main caches inside
GitHub's 10 GB repository cache quota. Trusted main SwiftPM and Xcode caches
are untouched. Deletion runs only from the separate protected-main workflow.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess

CANDIDATE_BUDGET_BYTES = 6_000_000_000
CANDIDATE_KEY = re.compile(
    r"arkdeck-(?P<kind>swiftpm|xcode)-candidate-v1-(?P<branch>[0-9a-f]{64})-"
    r"(?:Linux|macOS)-(?:X64|ARM64)-xcode-27\.0-"
    r"(?:mc1-)?(?P<image>image-[A-Za-z0-9._]+-)?[0-9a-f]{64}-[0-9a-f]{40}\Z"
)


def candidate_removals(entries: list[dict]) -> list[dict]:
    """Only our branch-scoped candidates, newest first under a strict budget."""
    remove, kept = [], set()
    remaining = CANDIDATE_BUDGET_BYTES
    for entry in sorted(entries, key=lambda x: (x["created_at"], x["id"]), reverse=True):
        match = CANDIDATE_KEY.fullmatch(entry["key"])
        ref, version = entry["ref"], entry.get("version")
        if not match or not ref.startswith("refs/heads/agent/") or not version:
            continue
        if match["branch"] != hashlib.sha256(ref.encode()).hexdigest():
            continue
        group = (ref, match["kind"], match["image"] or "", version)
        size = entry.get("size_in_bytes")
        if not isinstance(size, int) or size < 0:
            continue
        if group in kept or size > remaining:
            remove.append(entry)
        else:
            kept.add(group)
            remaining -= size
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
    selected = candidate_removals(entries)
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
