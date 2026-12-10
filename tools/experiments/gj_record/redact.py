"""The record carries SHA-256s, IDs, counts, states and UTC times only.

Redaction is by construction: `assemble` copies named fields, never a whole
Runtime answer. This module is the second line. It collects every literal the
raw outputs and arguments carry that could identify a device, a host account
or a path (connect keys, serials, USB instance IDs, paths, display names) and
refuses a record that contains any of them, or anything shaped like a path or
a network connect key.
"""

from __future__ import annotations

import re

from .run import Run

# Keys whose string values in a Runtime answer name a device, a host or a path.
SENSITIVE_KEYS = (
    "connectKey",
    "candidateKey",
    "usbTopology",
    "backupPath",
    "targetPath",
    "serial",
    "serialNumber",
    "usbSerial",
    "instanceId",
    "deviceInstanceId",
    "locationPath",
    "topology",
    "displayName",
    "hostName",
    "account",
    "user",
    "path",
    "daemonPath",
    "socketPath",
    "executablePath",
    "endpoint",
    "root",
    "rootPath",
    "projectRoot",
    "destination",
    "file",
    "workingDirectory",
)
# Arguments whose value is a path or an account literal.
SENSITIVE_OPTIONS = (
    "--file",
    "--destination",
    "--inputs-file",
    "--root",
    "--daemon",
    "--keystore",
    "--certificate",
    "--profile",
    "--java",
    "--jar",
    "--build-profile",
    "--candidate",
)
_PATTERNS = (
    ("a drive path", re.compile(r"(?<![A-Za-z0-9])[A-Za-z]:[\\/]")),
    ("a UNC or escaped path", re.compile(r"\\\\")),
    ("a home path", re.compile(r"/(?:Users|home|private|var/folders)/")),
    ("a tilde home path", re.compile(r"(?<![A-Za-z0-9_])~/")),
    ("a file URL", re.compile(r"\bfile://", re.IGNORECASE)),
    ("an environment path", re.compile(r"%[A-Z_]+%")),
    ("an address:port connect key", re.compile(r"\b\d{1,3}(?:\.\d{1,3}){3}:\d{1,5}\b")),
    (
        "an IPv6 address:port connect key",
        re.compile(r"\[[0-9A-Fa-f]{0,4}(?::[0-9A-Fa-f]{0,4}){2,7}\]:\d{1,5}"),
    ),
    (
        "a PEM private key header",
        re.compile(r"-----BEGIN (?:[A-Z0-9 ]+ )?PRIVATE KEY-----"),
    ),
    (
        "a Bearer authorization token",
        re.compile(
            r"(?:\bAuthorization\s*:\s*Bearer[ \t]+\S+|\bBearer[ \t]+(?:[A-Za-z0-9._~+/=-]{8,}))"
        ),
    ),
)
_DIGEST = re.compile(r"^(?:sha256:)?[0-9a-f]{64}$")


class RedactionError(Exception):
    pass


def sensitive_literals(run: Run) -> set[str]:
    literals = set(run.strings(SENSITIVE_KEYS))
    option_prefixes = tuple(f"{option}=" for option in SENSITIVE_OPTIONS)
    for step in run.steps:
        arguments = step.entry["arguments"]
        for index, token in enumerate(arguments):
            if token in SENSITIVE_OPTIONS and index + 1 < len(arguments):
                literals.add(arguments[index + 1])
                continue
            for prefix in option_prefixes:
                if token.startswith(prefix):
                    literals.add(token[len(prefix) :])
                    break
    # A digest is published by design; a very short literal would match by
    # accident (a `path` of "/" or a key of "1").
    return {value for value in literals if len(value) >= 6 and not _DIGEST.match(value)}


def check(text: str, literals: set[str]) -> None:
    folded_text = text.casefold()
    for literal in sorted(literals, key=len, reverse=True):
        if literal.casefold() in folded_text:
            raise RedactionError(
                f"the record would carry a raw identifying literal ({len(literal)} characters) "
                "from the Runtime's outputs; refusing"
            )
    for name, pattern in _PATTERNS:
        if pattern.search(text):
            raise RedactionError(f"the record would carry {name}; refusing")
