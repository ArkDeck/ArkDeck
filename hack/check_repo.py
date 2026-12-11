#!/usr/bin/env python3
"""Read-only repository contract, zero-drift, and source-hygiene lint suite.

Replaces prose governance and SDD checks with deterministic machine rules:
  1. Retired SDD / doc-governance directories and scripts stay absent;
  2. Structured YAML/JSON contracts under api/, catalog/, .github/, hack/
     parse cleanly with duplicate mapping/object keys and blank docs rejected;
  3. api/contracts/capability-registry.yaml is closed and acyclic, and
     api/{contracts,integrations,recovery}/ carry no dangling openspec/ or
     docs/archive/ paths and close on pinned base registry hashes;
  4. Operation Catalog (catalog/**) validates closed step/safety invariants
     with zero generated drift (hack/catalog_gen/generate.py --check);
  5. Control-plane Swift ClientKit models have zero drift from protocol
     schemas (generate-clientkit-models.py --check);
  6. Release version and build number stay in lockstep across Xcode project
     and helper plists (hack/release/release_version.py check);
  7. Tracked text files contain no unresolved merge conflict markers, live
     credential tokens, private key PEM blocks (outside tests), or unredacted
     local user home directory paths;
  8. hack/README.md documents every tracked first-level entry under hack/ and
     names no retired SDD script.

Exit code: 0 = pass; 1 = one or more lint errors.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import subprocess
import sys
from pathlib import Path

import yaml


DEFAULT_REPO = Path(__file__).resolve().parent.parent

RETIRED_PATHS: tuple[str, ...] = (
    "openspec",
    "docs/ArchitectureRules.md",
    "docs/archive",
    "api/contracts/provider-contracts.md",
    "hack/agent-guides",
    "hack/check-sdd.sh",
    "hack/check_sdd.py",
    "hack/bootstrap-sdd.sh",
    "hack/requirements-sdd.txt",
    "hack/check_union_merge.py",
    "hack/rebase-union.sh",
    "hack/tests/test_check_sdd.py",
    "hack/tests/test_sdd_runtime_entry.py",
    "tools/experiments/host_loop",
    ".github/workflows/sdd-guard.yml",
)

RETIRED_HACK_ENTRIES: tuple[str, ...] = (
    "agent-guides",
    "check-sdd.sh",
    "check_sdd.py",
    "bootstrap-sdd.sh",
    "requirements-sdd.txt",
    "check_union_merge.py",
    "rebase-union.sh",
)

STRUCTURED_TREES: tuple[str, ...] = ("api", "catalog", ".github", "hack")

FROZEN_HISTORICAL_PROVENANCE_SHAS: dict[str, str] = {
    "api/integrations/openharmony/readonly-probes.yaml": (
        "b0ac1564109b8138c7a73cbb83684400967633f6e6b04701175a22d314d88da6"
    ),
    "api/integrations/openharmony/trace-probes/1.0.0/registry.yaml": (
        "5825db47f97dea3bddaede95b7c6401fa898bf9dd2c6c5c783628d9a89ffcde3"
    ),
}

ALLOWED_SYNTHETIC_HOME_USERS: frozenset[str] = frozenset(
    {
        "...",
        "Shared",
        "alice",
        "bob",
        "dev",
        "example",
        "fixture",
        "me",
        "operator",
        "private",
        "reviewer",
        "runner",
        "someoneelse",
        "tester",
        "user",
        "username",
        "your-name",
    }
)

BINARY_SUFFIXES: frozenset[str] = frozenset(
    {
        ".a",
        ".bin",
        ".dylib",
        ".htrace",
        ".icns",
        ".ico",
        ".jpg",
        ".jpeg",
        ".o",
        ".pdf",
        ".png",
        ".so",
        ".systrace",
        ".ttf",
        ".woff",
        ".woff2",
        ".zip",
    }
)

HOME_PATH_RE = re.compile(
    r"(?<![A-Za-z0-9._-])(?:/Users/|/home/|[A-Za-z]:\\Users\\|[A-Za-z]:/Users/)([A-Za-z0-9._-]+)(?:[/\\])"
)
CONFLICT_MARKER_RE = re.compile(r"^(?:<<<<<<< |=======$|>>>>>>> )", re.MULTILINE)
PRIVATE_KEY_RE = re.compile(r"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----")
CREDENTIAL_TOKEN_RE = re.compile(
    r"\b(?:ghp_[A-Za-z0-9]{36}|github_pat_[A-Za-z0-9_]{20,}|AKIA[0-9A-Z]{16}|glpat-[A-Za-z0-9\-_]{20,})\b"
)


class StrictLoader(yaml.SafeLoader):
    """YAML SafeLoader that rejects duplicate mapping keys."""


def _strict_map(loader: yaml.Loader, node: yaml.MappingNode, deep: bool = False) -> dict:
    mapping: dict = {}
    for key_node, value_node in node.value:
        key = loader.construct_object(key_node, deep=deep)
        if key in mapping:
            raise yaml.YAMLError(f"duplicate mapping key: {key!r}")
        mapping[key] = loader.construct_object(value_node, deep=deep)
    return mapping


StrictLoader.add_constructor(
    yaml.resolver.BaseResolver.DEFAULT_MAPPING_TAG, _strict_map
)


def _strict_json_pairs(pairs: list[tuple[str, object]]) -> dict[str, object]:
    obj: dict[str, object] = {}
    for key, value in pairs:
        if key in obj:
            raise ValueError(f"duplicate JSON object key: {key!r}")
        obj[key] = value
    return obj


def _rel(repo: Path, path: Path) -> str:
    try:
        return str(path.relative_to(repo)).replace("\\", "/")
    except ValueError:
        return str(path)


def load_strict_yaml(repo: Path, path: Path, errors: list[str]) -> object | None:
    try:
        text = path.read_text(encoding="utf-8")
        data = yaml.load(text, Loader=StrictLoader)
    except Exception as exc:  # noqa: BLE001
        errors.append(f"ERROR {_rel(repo, path)}: YAML parse failed: {exc}")
        return None
    if data is None:
        errors.append(f"ERROR {_rel(repo, path)}: YAML document is empty or null")
        return None
    return data


def load_strict_json(repo: Path, path: Path, errors: list[str]) -> object | None:
    try:
        text = path.read_text(encoding="utf-8")
        return json.loads(text, object_pairs_hook=_strict_json_pairs)
    except Exception as exc:  # noqa: BLE001
        errors.append(f"ERROR {_rel(repo, path)}: JSON parse failed: {exc}")
        return None


def check_retired_governance_paths(repo: Path, errors: list[str]) -> None:
    for rel_path in RETIRED_PATHS:
        candidate = repo / rel_path
        if candidate.exists() or candidate.is_symlink():
            errors.append(
                f"ERROR {rel_path}: retired SDD/doc-governance path must not exist"
            )


def check_structured_documents(repo: Path, errors: list[str]) -> None:
    for tree in STRUCTURED_TREES:
        root = repo / tree
        if not root.is_dir():
            continue
        for path in sorted(root.rglob("*")):
            if not path.is_file() or "__pycache__" in path.parts:
                continue
            if path.suffix in (".yaml", ".yml"):
                load_strict_yaml(repo, path, errors)
            elif path.suffix == ".json":
                load_strict_json(repo, path, errors)


def check_api_and_integration_contracts(repo: Path, errors: list[str]) -> None:
    cap_path = repo / "api" / "contracts" / "capability-registry.yaml"
    if cap_path.is_file():
        data = load_strict_yaml(repo, cap_path, errors)
        if isinstance(data, dict):
            caps = data.get("capabilities")
            if not isinstance(caps, list) or not caps:
                errors.append(
                    f"ERROR {_rel(repo, cap_path)}: capabilities must be a non-empty list"
                )
            else:
                by_id: dict[str, list[str]] = {}
                for row in caps:
                    if not isinstance(row, dict) or not isinstance(row.get("id"), str):
                        errors.append(
                            f"ERROR {_rel(repo, cap_path)}: capability entry missing string id"
                        )
                        continue
                    cid = row["id"]
                    if cid in by_id:
                        errors.append(
                            f"ERROR {_rel(repo, cap_path)}: duplicate capability id {cid}"
                        )
                    rel_cls = row.get("release")
                    if rel_cls not in ("required", "optional"):
                        errors.append(
                            f"ERROR {_rel(repo, cap_path)}: {cid} invalid release class {rel_cls!r}"
                        )
                    reqs = row.get("requires", [])
                    if not isinstance(reqs, list) or not all(
                        isinstance(item, str) for item in reqs
                    ):
                        errors.append(
                            f"ERROR {_rel(repo, cap_path)}: {cid} requires must be a string list"
                        )
                        reqs = []
                    by_id[cid] = list(reqs)

                for cid, reqs in by_id.items():
                    for dep in reqs:
                        if dep not in by_id:
                            errors.append(
                                f"ERROR {_rel(repo, cap_path)}: {cid} requires unknown capability {dep}"
                            )

                state: dict[str, int] = {}

                def visit(node: str) -> bool:
                    state[node] = 1
                    for dep in by_id.get(node, ()):
                        if dep not in by_id:
                            continue
                        if state.get(dep) == 1 or (state.get(dep, 0) == 0 and visit(dep)):
                            return True
                    state[node] = 2
                    return False

                for cid in by_id:
                    if state.get(cid, 0) == 0 and visit(cid):
                        errors.append(
                            f"ERROR {_rel(repo, cap_path)}: cycle detected in capability requires graph at {cid}"
                        )
                        break

    for subtree in ("contracts", "integrations", "recovery"):
        root = repo / "api" / subtree
        if not root.is_dir():
            continue
        for path in sorted(root.rglob("*")):
            if not path.is_file() or path.suffix in BINARY_SUFFIXES:
                continue
            try:
                text = path.read_text(encoding="utf-8")
            except UnicodeDecodeError:
                continue
            rel_path = _rel(repo, path)
            frozen_sha = FROZEN_HISTORICAL_PROVENANCE_SHAS.get(rel_path)
            if "openspec/" in text:
                if (
                    frozen_sha is None
                    or hashlib.sha256(path.read_bytes()).hexdigest() != frozen_sha
                ):
                    errors.append(
                        f"ERROR {rel_path}: active API contract references retired openspec/ path"
                    )
            if "docs/archive/" in text:
                errors.append(
                    f"ERROR {rel_path}: active API contract references retired docs/archive/ path"
                )

    rep_reg = (
        repo
        / "api"
        / "integrations"
        / "openharmony"
        / "trace-probes"
        / "representations"
        / "1.0.0"
        / "registry.json"
    )
    if rep_reg.is_file():
        doc = load_strict_json(repo, rep_reg, errors)
        if isinstance(doc, dict) and isinstance(doc.get("baseRegistry"), dict):
            base = doc["baseRegistry"]
            for path_key, sha_key in (
                ("path", "sha256"),
                ("resourcesPath", "resourcesSha256"),
            ):
                rel_target = base.get(path_key)
                expected_sha = base.get(sha_key)
                if not isinstance(rel_target, str) or not rel_target:
                    errors.append(
                        f"ERROR {_rel(repo, rep_reg)}: baseRegistry.{path_key} missing"
                    )
                    continue
                target = repo / rel_target
                if not target.is_file():
                    errors.append(
                        f"ERROR {_rel(repo, rep_reg)}: baseRegistry.{path_key} does not exist: {rel_target}"
                    )
                    continue
                actual_sha = hashlib.sha256(target.read_bytes()).hexdigest()
                if actual_sha != expected_sha:
                    errors.append(
                        f"ERROR {_rel(repo, rep_reg)}: baseRegistry.{sha_key} mismatch for {rel_target}: "
                        f"expected {expected_sha}, got {actual_sha}"
                    )


def check_operation_catalog(repo: Path, errors: list[str]) -> None:
    gen_script = repo / "hack" / "catalog_gen" / "generate.py"
    if not gen_script.is_file() or not (repo / "catalog" / "operations").is_dir():
        return
    completed = subprocess.run(
        [sys.executable, str(gen_script), "--check"],
        cwd=repo,
        check=False,
        capture_output=True,
        text=True,
    )
    if completed.returncode != 0:
        detail = (completed.stderr or completed.stdout).strip() or "catalog drift check failed"
        for line in detail.splitlines():
            errors.append(f"ERROR catalog/: {line}")


def check_clientkit_models(repo: Path, errors: list[str]) -> None:
    script = (
        repo
        / "apple"
        / "Packages"
        / "ArkDeckKit"
        / "Scripts"
        / "generate-clientkit-models.py"
    )
    if not script.is_file():
        return
    completed = subprocess.run(
        [sys.executable, str(script), "--check"],
        cwd=repo,
        check=False,
        capture_output=True,
        text=True,
    )
    if completed.returncode != 0:
        detail = (completed.stderr or completed.stdout).strip() or "ClientKit model drift"
        errors.append(f"ERROR {_rel(repo, script)}: {detail}")


def check_release_version(repo: Path, errors: list[str]) -> None:
    script = repo / "hack" / "release" / "release_version.py"
    if not script.is_file():
        return
    completed = subprocess.run(
        [sys.executable, str(script), "check"],
        cwd=repo,
        check=False,
        capture_output=True,
        text=True,
    )
    if completed.returncode != 0:
        detail = (completed.stderr or completed.stdout).strip() or "release version drift"
        errors.append(f"ERROR {_rel(repo, script)}: {detail}")


def _tracked_files(repo: Path) -> list[Path]:
    completed = subprocess.run(
        ["git", "-C", str(repo), "ls-files", "-z"],
        check=False,
        capture_output=True,
    )
    if completed.returncode == 0:
        entries = [
            item.decode("utf-8", errors="surrogateescape")
            for item in completed.stdout.split(b"\x00")
            if item
        ]
        return [repo / entry for entry in sorted(entries) if (repo / entry).is_file()]
    return [
        path
        for path in sorted(repo.rglob("*"))
        if path.is_file()
        and ".git" not in path.parts
        and "__pycache__" not in path.parts
    ]


def _is_test_or_fixture_path(rel_path: str) -> bool:
    name = Path(rel_path).name
    return (
        "/Tests/" in f"/{rel_path}"
        or "/tests/" in f"/{rel_path}"
        or "/Fixtures/" in f"/{rel_path}"
        or "/fixtures/" in f"/{rel_path}"
        or name.startswith("test_")
        or name.endswith("_test.py")
        or name.endswith("Tests.swift")
    )


def check_tracked_source_hygiene(repo: Path, errors: list[str]) -> None:
    for path in _tracked_files(repo):
        rel_path = _rel(repo, path)
        if path.suffix.lower() in BINARY_SUFFIXES or path.name == "trace_streamer":
            continue
        try:
            raw = path.read_bytes()
        except OSError as exc:
            errors.append(f"ERROR {rel_path}: unreadable file: {exc}")
            continue
        if b"\x00" in raw:
            continue
        try:
            text = raw.decode("utf-8")
        except UnicodeDecodeError:
            continue

        if CONFLICT_MARKER_RE.search(text):
            errors.append(f"ERROR {rel_path}: unresolved Git merge conflict marker")

        if not _is_test_or_fixture_path(rel_path) and PRIVATE_KEY_RE.search(text):
            errors.append(f"ERROR {rel_path}: private key PEM block in non-test file")

        token_match = CREDENTIAL_TOKEN_RE.search(text)
        if token_match and not _is_test_or_fixture_path(rel_path):
            errors.append(
                f"ERROR {rel_path}: credential token pattern detected ({token_match.group(0)[:8]}...)"
            )

        for match in HOME_PATH_RE.finditer(text):
            username = match.group(1)
            if username not in ALLOWED_SYNTHETIC_HOME_USERS:
                errors.append(
                    f"ERROR {rel_path}: unredacted workstation user path ({match.group(0)!r})"
                )
                break


def check_hack_boundary_map(repo: Path, errors: list[str]) -> None:
    readme = repo / "hack" / "README.md"
    if not readme.is_file():
        return
    readme_text = readme.read_text(encoding="utf-8")
    first_level: set[str] = set()
    for path in _tracked_files(repo):
        rel_path = _rel(repo, path)
        if rel_path.startswith("hack/"):
            parts = rel_path.split("/")
            if len(parts) >= 2:
                first_level.add(parts[1])
    for entry in sorted(first_level):
        if f"`{entry}`" not in readme_text and f"`{entry}/`" not in readme_text:
            errors.append(
                f"ERROR hack/README.md: missing boundary-map entry for hack/{entry}"
            )
    for retired in RETIRED_HACK_ENTRIES:
        if f"`{retired}`" in readme_text or f"`{retired}/`" in readme_text:
            errors.append(
                f"ERROR hack/README.md: still lists retired SDD entry `{retired}`"
            )


def run_all_checks(
    repo: Path,
    *,
    run_generators: bool = True,
) -> list[str]:
    errors: list[str] = []
    check_retired_governance_paths(repo, errors)
    check_structured_documents(repo, errors)
    check_api_and_integration_contracts(repo, errors)
    if run_generators:
        check_operation_catalog(repo, errors)
        check_clientkit_models(repo, errors)
        check_release_version(repo, errors)
    check_tracked_source_hygiene(repo, errors)
    check_hack_boundary_map(repo, errors)
    try:
        import check_repo_hygiene  # noqa: PLC0415
    except ImportError:
        sys.path.insert(0, str(DEFAULT_REPO / "hack"))
        import check_repo_hygiene  # noqa: PLC0415
    errors.extend(check_repo_hygiene.run_all_checks(repo))
    return errors


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--repo-root",
        type=Path,
        default=DEFAULT_REPO,
        help="Repository root to check (defaults to the checkout containing hack/).",
    )
    args = parser.parse_args(argv)
    repo = args.repo_root.resolve()
    errors = run_all_checks(repo)
    for item in errors:
        print(item, file=sys.stderr)
    print(f"check_repo: {len(errors)} error(s)")
    return 1 if errors else 0


if __name__ == "__main__":
    raise SystemExit(main())
