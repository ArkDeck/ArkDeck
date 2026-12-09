"""The published Catalog a record is judged against.

The digest and the canonical operation set come from the generated canonical
Catalog JSON (`hack/catalog_gen/generate.py` writes it and CI holds it in
lockstep with `catalog/`), read from a git revision rather than the working
tree, so an uncommitted Catalog edit can never become the expected digest.
The digest is recomputed from the canonical JSON as the generator computes it.
"""

from __future__ import annotations

import hashlib
import json
import re
import subprocess
from dataclasses import dataclass
from pathlib import Path

GENERATED_CATALOG = "catalog/generated/catalog-canonical.json"
_REVISION = re.compile(r"^[0-9a-f]{40}$")
_DIGEST = re.compile(r"^[0-9a-f]{64}$")


class CatalogError(Exception):
    pass


@dataclass(frozen=True)
class Catalog:
    revision: str
    digest: str
    operations: tuple[str, ...]


def parse_generated(text: str) -> tuple[str, tuple[str, ...]]:
    try:
        envelope = json.loads(text)
    except ValueError as error:
        raise CatalogError(f"{GENERATED_CATALOG} is not valid JSON: {error}") from error
    if not isinstance(envelope, dict):
        raise CatalogError(f"{GENERATED_CATALOG} has no Catalog digest or canonical JSON")
    digest = envelope.get("catalogDigest")
    documents = envelope.get("operations")
    if not isinstance(digest, str) or not _DIGEST.match(digest) or not isinstance(documents, list):
        raise CatalogError(f"{GENERATED_CATALOG} has no Catalog digest or canonical JSON")
    canonical = json.dumps(documents, ensure_ascii=True, sort_keys=True, separators=(",", ":"))
    if hashlib.sha256(canonical.encode("utf-8")).hexdigest() != digest:
        raise CatalogError(f"{GENERATED_CATALOG}: the canonical JSON does not hash to its digest")
    operations = []
    for document in documents:
        if document.get("aliasFor") is not None:
            continue
        reference = document["id"]
        if "version" in document:
            reference = f"{reference}@{document['version']}"
        operations.append(reference)
    return digest, tuple(sorted(operations))


def _git(repo: Path, *args: str) -> str:
    completed = subprocess.run(
        ["git", "-C", str(repo), *args],
        capture_output=True,
        text=True,
        encoding="utf-8",
        check=False,
    )
    if completed.returncode != 0:
        raise CatalogError(f"git {' '.join(args)} failed: {completed.stderr.strip()}")
    return completed.stdout


def at_revision(repo: Path, revision: str) -> Catalog:
    full = _git(repo, "rev-parse", "--verify", f"{revision}^{{commit}}").strip()
    if not _REVISION.match(full):
        raise CatalogError(f"{revision} does not name a commit")
    digest, operations = parse_generated(_git(repo, "show", f"{full}:{GENERATED_CATALOG}"))
    return Catalog(full, digest, operations)


def on_protected_main(repo: Path, revision: str, main: str) -> bool:
    completed = subprocess.run(
        ["git", "-C", str(repo), "merge-base", "--is-ancestor", revision, main],
        capture_output=True,
        check=False,
    )
    if completed.returncode not in (0, 1):
        raise CatalogError(f"cannot tell whether {revision} is on {main}")
    return completed.returncode == 0
