#!/usr/bin/env python3
"""Build ArkDeckKit once and run its full XCTest + Swift Testing suite fast.

Why this runner exists:
  1. `swift test --parallel` spawns one fresh `xctest` process per test method
     (~2,400 process launches + 2,400 dlopen()s of a 120+ MB Mach-O test bundle),
     spending most of its wall time on dynamic linker overhead instead of tests.
  2. macOS `FileManager.default.temporaryDirectory` ignores `$TMPDIR`, pinning
     thousands of durability-test `F_FULLFSYNC` / SQLite `PRAGMA synchronous=FULL`
     barriers onto the shared SSD queue across parallel workers.

This runner keeps 100% of test coverage and 100% of production durability code
paths intact:
  - Compiles once via `run-swiftpm.sh build --build-tests` (single build, no
    multi-shard recompilation).
  - Mounts an ephemeral APFS RAM disk (when enabled on macOS) and exports
    `ARKDECK_TEST_TMPDIR` so real APFS `F_FULLFSYNC` / WAL syncs run without SSD
    flush contention; always detaches the RAM disk on exit.
  - Enumerates every XCTest via `run-swiftpm.sh test --skip-build
    --disable-swift-testing list`, isolates timing-sensitive classes such as
    `ViewerScalePerformanceTests` for a serial pass, and distributes the rest
    round-robin into batched `xctest -XCTest spec1,spec2,...` worker processes.
  - Runs the full Swift Testing suite via `run-swiftpm.sh test --skip-build
    --disable-xctest --enable-swift-testing`.
  - Fails closed unless every enumerated XCTest executed with zero failures and
    Swift Testing passed with a positive test count.
"""

from __future__ import annotations

import argparse
import atexit
import concurrent.futures
import dataclasses
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from typing import Mapping, Sequence


REPO_ROOT = Path(__file__).resolve().parents[4]
DEFAULT_RUN_SWIFTPM = REPO_ROOT / "apple/Packages/ArkDeckKit/Scripts/run-swiftpm.sh"
DEFAULT_SERIAL_CLASSES = ("ViewerScalePerformanceTests",)
SMALL_TARGET_THRESHOLD = 16
# Long-running contract tests observed in CI are placed on distinct workers first
# (LPT scheduling) so two slow tests never serialize on the same worker tail.
HEAVY_XCTEST_SPECS = (
    "ArkDeckContractTests.ManualUIFlashBridgeContractTests/testBridgeAOTCompilesBeforeConstructingTheClangBackedXPCInterface",
    "ArkDeckContractTests.DurableImportContractTests/testInspectionAndReleaseRefusalsCarryTheImportOwnersCodeMessageAndEvidence",
    "ArkDeckContractTests.ManualUIFlashBridgeContractTests/testAOTCompileRemovesStaleDigestDirectoriesAndNothingElse",
    "ArkDeckContractTests.AgentDaemonContractTests/testWorkspacePresetAndProjectMutationControlFramesRecordTheirRefusals",
    "ArkDeckContractTests.APIBaselineGateContractTests/testExternalConsumerBaselineBuildsAgainstThePublishedPublicAPI",
    "ArkDeckContractTests.ManualUIFlashDriverContractTests/testCandidateProgramCannotNameTargetArchivePlanValueOrSubmit",
)
# macOS `/usr/bin/python3` is an `xcrun` shim that injects these variables into
# its child environment (including CommandLineTools `SDKROOT`), which both
# mismatches a pinned `DEVELOPER_DIR` and perturbs SwiftPM's `MANIFEST_CACHE`
# environment hash.
XCRUN_SHIM_ENV_KEYS = (
    "CPATH",
    "LIBRARY_PATH",
    "MANPATH",
    "SDKROOT",
    "__CF_USER_TEXT_ENCODING",
    "__PYVENV_LAUNCHER__",
)

XCTEST_SPEC_RE = re.compile(
    r"^(?P<target>[A-Za-z_][A-Za-z0-9_]*)\.(?P<cls>[A-Za-z0-9_.]+)/(?P<method>[^\s,/]+)$"
)
TOP_LEVEL_SUITE_RE = re.compile(
    r"^Test Suite '(?:All|Selected) tests' (?:passed|failed) at "
)
EXECUTED_RE = re.compile(
    r"Executed (?P<executed>\d+) tests?, with "
    r"(?:(?P<skipped>\d+) tests? skipped and )?"
    r"(?P<failures>\d+) failures? \((?P<unexpected>\d+) unexpected\)"
)
TEST_CASE_DURATION_RE = re.compile(
    r"^Test Case '-\[(?P<name>[^\]]+)\]' (?:passed|failed) \((?P<seconds>[0-9.]+) seconds\)\."
)
SWIFT_TESTING_RUN_RE = re.compile(r"Test run with (?P<count>\d+) tests?")


class RunnerError(RuntimeError):
    """Fail-closed error raised when build, discovery, or accounting drifts."""


@dataclasses.dataclass(frozen=True)
class XCTestBatch:
    worker_id: int
    target: str
    specs: tuple[str, ...]
    serial: bool = False


@dataclasses.dataclass(frozen=True)
class XCTestSummary:
    executed: int
    skipped: int
    failures: int
    unexpected: int


@dataclasses.dataclass(frozen=True)
class BatchResult:
    batch: XCTestBatch
    returncode: int
    duration_seconds: float
    summary: XCTestSummary | None
    output: str
    slowest_cases: tuple[tuple[float, str], ...]


def resolve_cache_root(env: Mapping[str, str], repo_root: Path) -> Path:
    """Mirror `run-swiftpm.sh` cache root resolution rules."""
    raw = env.get("ARKDECK_SWIFTPM_CACHE_ROOT", "").strip()
    if not raw:
        xdg = env.get("XDG_CACHE_HOME", "").strip()
        home = env.get("HOME", "").strip()
        if xdg:
            raw = os.path.join(xdg, "com.arkdeck.ArkDeck/SwiftPM/ArkDeckKit")
        elif home:
            raw = os.path.join(home, "Library/Caches/com.arkdeck.ArkDeck/SwiftPM/ArkDeckKit")
        else:
            raise RunnerError(
                "HOME and XDG_CACHE_HOME are unset; set ARKDECK_SWIFTPM_CACHE_ROOT"
            )
    if not os.path.isabs(raw):
        raise RunnerError(f"cache root must be absolute: {raw}")
    resolved_repo = repo_root.resolve()
    resolved_candidate = Path(raw).resolve()
    try:
        resolved_candidate.relative_to(resolved_repo)
    except ValueError:
        return resolved_candidate
    raise RunnerError(f"cache root must be outside the worktree: {resolved_candidate}")


def parse_xctest_list(stdout: str) -> list[tuple[str, str]]:
    """Parse `swift test --skip-build --disable-swift-testing list` output."""
    specs: list[tuple[str, str]] = []
    seen: set[str] = set()
    for raw_line in stdout.splitlines():
        line = raw_line.strip()
        if not line:
            continue
        match = XCTEST_SPEC_RE.fullmatch(line)
        if match is None:
            continue
        if line in seen:
            raise RunnerError(f"duplicate XCTest spec discovered: {line}")
        seen.add(line)
        specs.append((match.group("target"), line))
    if not specs:
        raise RunnerError("XCTest discovery returned zero tests")
    return specs


def _is_serial_spec(spec: str, serial_classes: frozenset[str]) -> bool:
    if not serial_classes:
        return False
    match = XCTEST_SPEC_RE.fullmatch(spec)
    if match is None:
        return False
    cls = match.group("cls")
    return cls in serial_classes or cls.rsplit(".", 1)[-1] in serial_classes


def _chunk_specs(specs: Sequence[str], max_arg_bytes: int) -> list[tuple[str, ...]]:
    if max_arg_bytes <= 0:
        raise RunnerError("max_arg_bytes must be positive")
    chunks: list[tuple[str, ...]] = []
    current: list[str] = []
    current_bytes = 0
    for spec in specs:
        spec_bytes = len(spec.encode("utf-8"))
        added = spec_bytes + (1 if current else 0)
        if current and current_bytes + added > max_arg_bytes:
            chunks.append(tuple(current))
            current = [spec]
            current_bytes = spec_bytes
        else:
            current.append(spec)
            current_bytes += added
    if current:
        chunks.append(tuple(current))
    return chunks


def partition_tests(
    discovered: Sequence[tuple[str, str]],
    *,
    workers: int,
    serial_classes: Sequence[str] = DEFAULT_SERIAL_CLASSES,
    max_arg_bytes: int = 128_000,
) -> tuple[list[list[XCTestBatch]], list[XCTestBatch]]:
    """Split discovered XCTests into balanced parallel worker queues + serial batches.

    Large targets (> SMALL_TARGET_THRESHOLD methods) are distributed round-robin
    across all workers so heavy classes (e.g. DiagnosticsAndHAPContractTests,
    DurableImportContractTests) execute concurrently instead of stranding one worker.
    Small targets stay in a single `xctest` invocation to avoid redundant dyld loads.
    """
    if workers <= 0:
        raise RunnerError("workers must be a positive integer")
    serial_set = frozenset(serial_classes)

    parallel_by_target: dict[str, list[str]] = {}
    serial_by_target: dict[str, list[str]] = {}
    for target, spec in discovered:
        if _is_serial_spec(spec, serial_set):
            serial_by_target.setdefault(target, []).append(spec)
        else:
            parallel_by_target.setdefault(target, []).append(spec)

    worker_queues: list[list[XCTestBatch]] = [[] for _ in range(workers)]
    next_small_worker = 0

    for target in sorted(parallel_by_target):
        specs = parallel_by_target[target]
        if len(specs) <= SMALL_TARGET_THRESHOLD or workers == 1:
            wid = next_small_worker % workers
            next_small_worker += 1
            for chunk in _chunk_specs(specs, max_arg_bytes):
                worker_queues[wid].append(
                    XCTestBatch(worker_id=wid, target=target, specs=chunk, serial=False)
                )
        else:
            per_worker: list[list[str]] = [[] for _ in range(workers)]
            heavy_rank = {spec: idx for idx, spec in enumerate(HEAVY_XCTEST_SPECS)}
            heavy = sorted(
                (s for s in specs if s in heavy_rank),
                key=lambda s: heavy_rank[s],
            )
            regular = [s for s in specs if s not in heavy_rank]
            # Place known heavy tests at index 0 of distinct workers first so
            # slow tests execute concurrently instead of stacking on one tail.
            for idx, spec in enumerate(heavy):
                per_worker[idx % workers].append(spec)
            offset = len(heavy) % workers
            for idx, spec in enumerate(regular):
                per_worker[(offset + idx) % workers].append(spec)
            for wid, wspecs in enumerate(per_worker):
                if not wspecs:
                    continue
                for chunk in _chunk_specs(wspecs, max_arg_bytes):
                    worker_queues[wid].append(
                        XCTestBatch(worker_id=wid, target=target, specs=chunk, serial=False)
                    )

    serial_batches: list[XCTestBatch] = []
    for target in sorted(serial_by_target):
        for chunk in _chunk_specs(serial_by_target[target], max_arg_bytes):
            serial_batches.append(
                XCTestBatch(worker_id=-1, target=target, specs=chunk, serial=True)
            )

    return [q for q in worker_queues if q], serial_batches


def locate_xctest_bundle(scratch_path: Path, target: str) -> Path:
    """Locate the compiled `.xctest` bundle for a SwiftPM test target."""
    candidates = (
        scratch_path / "out/Products/Debug" / f"{target}.xctest",
        scratch_path / "arm64-apple-macosx/debug" / f"{target}.xctest",
        scratch_path / "debug" / f"{target}.xctest",
        scratch_path / "arm64-apple-macosx/debug/ArkDeckKitPackageTests.xctest",
        scratch_path / "debug/ArkDeckKitPackageTests.xctest",
    )
    for candidate in candidates:
        if candidate.is_dir():
            return candidate
    searched = ", ".join(str(p) for p in candidates)
    raise RunnerError(f"could not locate .xctest bundle for target {target!r} (checked: {searched})")


def parse_xctest_summary(output: str) -> XCTestSummary | None:
    """Parse top-level XCTest `Selected tests` / `All tests` summary line."""
    top_level_ended = False
    found = False
    executed = 0
    skipped = 0
    failures = 0
    unexpected = 0
    for line in output.splitlines():
        if top_level_ended:
            match = EXECUTED_RE.search(line)
            if match is not None:
                executed += int(match.group("executed"))
                skipped += int(match.group("skipped") or 0)
                failures += int(match.group("failures"))
                unexpected += int(match.group("unexpected"))
                found = True
        top_level_ended = bool(TOP_LEVEL_SUITE_RE.match(line))
    if not found:
        return None
    return XCTestSummary(
        executed=executed,
        skipped=skipped,
        failures=failures,
        unexpected=unexpected,
    )


def parse_slowest_cases(output: str, limit: int = 10) -> tuple[tuple[float, str], ...]:
    cases: list[tuple[float, str]] = []
    for line in output.splitlines():
        match = TEST_CASE_DURATION_RE.match(line)
        if match is not None:
            cases.append((float(match.group("seconds")), match.group("name")))
    cases.sort(reverse=True)
    return tuple(cases[:limit])


def parse_swift_testing_count(output: str) -> int:
    total = 0
    for match in SWIFT_TESTING_RUN_RE.finditer(output):
        total += int(match.group("count"))
    return total


def resolve_xctest_executable(env: Mapping[str, str], explicit: str | None) -> str:
    if explicit:
        path = Path(explicit)
        if not path.is_absolute() or not os.access(path, os.X_OK):
            raise RunnerError(f"xctest executable must be an absolute executable path: {explicit}")
        return str(path)
    res = subprocess.run(
        ["xcrun", "--find", "xctest"],
        env=dict(env),
        text=True,
        capture_output=True,
        check=False,
    )
    if res.returncode != 0 or not res.stdout.strip():
        raise RunnerError(f"failed to locate xctest via xcrun: {res.stderr.strip()}")
    return res.stdout.strip()


def sanitize_swiftpm_env(env: Mapping[str, str]) -> dict[str, str]:
    """Strip env vars injected by macOS's `/usr/bin/python3` xcrun shim."""
    cleaned = dict(env)
    for key in XCRUN_SHIM_ENV_KEYS:
        cleaned.pop(key, None)
    return cleaned


def resolve_sdkroot(env: Mapping[str, str]) -> str | None:
    if sys.platform != "darwin":
        return env.get("SDKROOT", "").strip() or None
    probe_env = sanitize_swiftpm_env(env)
    res = subprocess.run(
        ["xcrun", "--sdk", "macosx", "--show-sdk-path"],
        env=probe_env,
        text=True,
        capture_output=True,
        check=False,
    )
    if res.returncode == 0 and res.stdout.strip():
        return res.stdout.strip()
    return env.get("SDKROOT", "").strip() or None


class EphemeralTestTmpDir:
    """Ephemeral APFS RAM disk (macOS) with clean fallback & guaranteed detach."""

    def __init__(self, *, ramdisk_mb: int, require_ramdisk: bool = False) -> None:
        self.ramdisk_mb = ramdisk_mb
        self.require_ramdisk = require_ramdisk
        self.device: str | None = None
        self.mount_point: Path | None = None
        self.fallback_dir: tempfile.TemporaryDirectory[str] | None = None
        self.path: Path | None = None
        self.using_ramdisk = False
        self._cleaned = False

    def __enter__(self) -> "EphemeralTestTmpDir":
        atexit.register(self.cleanup)
        if self.ramdisk_mb > 0 and sys.platform == "darwin":
            if self._try_mount_ramdisk():
                return self
            if self.require_ramdisk:
                raise RunnerError("failed to mount required APFS RAM disk")
        self.fallback_dir = tempfile.TemporaryDirectory(prefix="arkdeck-test-tmp-")
        self.path = Path(self.fallback_dir.name)
        os.chmod(self.path, 0o700)
        return self

    def _try_mount_ramdisk(self) -> bool:
        sectors = self.ramdisk_mb * 2048
        vol_name = "ADRam" if not Path("/Volumes/ADRam").exists() else f"ADRam{os.getpid()}"
        try:
            attach = subprocess.run(
                ["hdiutil", "attach", "-nomount", f"ram://{sectors}"],
                text=True,
                capture_output=True,
                check=True,
            )
            device = attach.stdout.strip().splitlines()[0].strip()
            if not device.startswith("/dev/disk"):
                raise RunnerError(f"unexpected hdiutil device: {device!r}")
            self.device = device
            subprocess.run(
                ["diskutil", "erasevolume", "APFS", vol_name, device],
                text=True,
                capture_output=True,
                check=True,
            )
            mount_point = Path("/Volumes") / vol_name
            if not mount_point.is_dir():
                raise RunnerError(f"APFS RAM disk mount point missing: {mount_point}")
            os.chmod(mount_point, 0o700)
            self.mount_point = mount_point
            test_dir = mount_point / "t"
            test_dir.mkdir(mode=0o700, exist_ok=True)
            os.chmod(test_dir, 0o700)
            self.path = test_dir
            self.using_ramdisk = True
            return True
        except Exception as exc:  # noqa: BLE001
            print(
                f"run-ci-swift-tests: WARNING: APFS RAM disk setup failed ({exc}); "
                "falling back to standard temporary directory",
                file=sys.stderr,
                flush=True,
            )
            self.cleanup()
            self._cleaned = False
            return False

    def cleanup(self) -> None:
        if self._cleaned:
            return
        self._cleaned = True
        if self.device is not None:
            dev = self.device
            self.device = None
            detach = subprocess.run(
                ["hdiutil", "detach", "-force", dev],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                check=False,
            )
            if detach.returncode != 0:
                subprocess.run(
                    ["diskutil", "eject", "-force", dev],
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    check=False,
                )
        if self.fallback_dir is not None:
            fb = self.fallback_dir
            self.fallback_dir = None
            fb.cleanup()

    def __exit__(self, exc_type, exc, tb) -> None:
        self.cleanup()


def _run_batch(
    batch: XCTestBatch,
    *,
    xctest_executable: str,
    bundle_path: Path,
    cwd: Path,
    env: Mapping[str, str],
) -> BatchResult:
    cmd = [xctest_executable, "-XCTest", ",".join(batch.specs), str(bundle_path)]
    t0 = time.monotonic()
    proc = subprocess.run(
        cmd,
        cwd=str(cwd),
        env=dict(env),
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        check=False,
    )
    dt = time.monotonic() - t0
    summary = parse_xctest_summary(proc.stdout)
    slowest = parse_slowest_cases(proc.stdout, limit=10)
    return BatchResult(
        batch=batch,
        returncode=proc.returncode,
        duration_seconds=dt,
        summary=summary,
        output=proc.stdout,
        slowest_cases=slowest,
    )


def _run_worker_queue(
    batches: Sequence[XCTestBatch],
    *,
    xctest_executable: str,
    bundles: Mapping[str, Path],
    cwd: Path,
    env: Mapping[str, str],
) -> list[BatchResult]:
    results: list[BatchResult] = []
    for batch in batches:
        results.append(
            _run_batch(
                batch,
                xctest_executable=xctest_executable,
                bundle_path=bundles[batch.target],
                cwd=cwd,
                env=env,
            )
        )
    return results


def _build_and_validate_summary(
    discovered_count: int,
    batch_results: Sequence[BatchResult],
    swift_testing_rc: int,
    swift_testing_count: int,
) -> tuple[int, int, int]:
    """Validate fail-closed coverage accounting across all XCTest + Swift Testing runs."""
    failed_batches: list[BatchResult] = []
    total_executed = 0
    total_skipped = 0
    total_failures = 0

    for res in batch_results:
        expected = len(res.batch.specs)
        if res.returncode != 0 or res.summary is None:
            failed_batches.append(res)
            continue
        total_executed += res.summary.executed
        total_skipped += res.summary.skipped
        total_failures += res.summary.failures + res.summary.unexpected
        if (
            res.summary.executed != expected
            or res.summary.failures != 0
            or res.summary.unexpected != 0
        ):
            failed_batches.append(res)

    if failed_batches:
        for res in failed_batches:
            label = "serial" if res.batch.serial else f"worker-{res.batch.worker_id}"
            print(
                f"\n=== FAILED XCTest batch ({label}, target={res.batch.target}, "
                f"expected={len(res.batch.specs)}, rc={res.returncode}, "
                f"summary={res.summary}) ===",
                file=sys.stderr,
                flush=True,
            )
            print(res.output, file=sys.stderr, flush=True)
        raise RunnerError(
            f"{len(failed_batches)} XCTest batch(es) failed or drifted from expected count"
        )

    if total_executed != discovered_count:
        raise RunnerError(
            f"XCTest execution count mismatch: executed {total_executed} != discovered {discovered_count}"
        )
    if total_failures != 0:
        raise RunnerError(f"XCTest reported {total_failures} failure(s)")
    if swift_testing_rc != 0:
        raise RunnerError(f"Swift Testing exited with status {swift_testing_rc}")
    if swift_testing_count <= 0:
        raise RunnerError(
            f"Swift Testing reported {swift_testing_count} executed tests (expected > 0)"
        )
    return total_executed, total_skipped, swift_testing_count


def _parse_args(argv: Sequence[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--workers", type=int, default=4)
    parser.add_argument("--ramdisk-mb", type=int, default=512)
    parser.add_argument("--require-ramdisk", action="store_true")
    parser.add_argument("--debug-info-format", choices=("dwarf", "none"), default=None)
    parser.add_argument("--skip-build", action="store_true")
    parser.add_argument(
        "--serial-class",
        action="append",
        dest="serial_classes",
        default=None,
        help="XCTest class name isolated to run serially after parallel batches.",
    )
    parser.add_argument("--max-arg-bytes", type=int, default=128_000)
    parser.add_argument("--xctest-executable", default=None)
    parser.add_argument("--run-swiftpm", type=Path, default=DEFAULT_RUN_SWIFTPM)
    return parser.parse_args(argv)


def main(argv: Sequence[str] | None = None) -> int:
    args = _parse_args(sys.argv[1:] if argv is None else argv)
    os.umask(0o077)
    overall_start = time.monotonic()

    env = sanitize_swiftpm_env(os.environ)
    run_swiftpm = args.run_swiftpm.resolve()
    repo_root = run_swiftpm.parents[4] if len(run_swiftpm.parents) >= 5 else REPO_ROOT
    cache_root = resolve_cache_root(env, repo_root)
    scratch_path = cache_root / "build"
    module_cache = cache_root / "ModuleCache"
    stable_package = cache_root / "workspace/apple/Packages/ArkDeckKit"

    serial_classes = (
        tuple(args.serial_classes)
        if args.serial_classes is not None
        else DEFAULT_SERIAL_CLASSES
    )

    debug_args = (
        ["-debug-info-format", args.debug_info_format]
        if args.debug_info_format
        else []
    )

    # Phase 1: Single build of all library + executable + test targets.
    build_seconds = 0.0
    if not args.skip_build:
        build_cmd = [
            "/bin/sh",
            str(run_swiftpm),
            "build",
            "--build-tests",
            "--only-use-versions-from-resolved-file",
            *debug_args,
        ]
        print(f"+ {' '.join(build_cmd)}", flush=True)
        t0 = time.monotonic()
        build_res = subprocess.run(build_cmd, env=env, check=False)
        build_seconds = time.monotonic() - t0
        if build_res.returncode != 0:
            print(
                f"run-ci-swift-tests: build failed (exit {build_res.returncode}) "
                f"after {build_seconds:.2f}s",
                file=sys.stderr,
                flush=True,
            )
            return build_res.returncode
        print(f"run-ci-swift-tests: build finished in {build_seconds:.2f}s", flush=True)

    # Phase 2 & 3: Enumerate 100% of XCTest methods while concurrently mounting
    # the ephemeral APFS RAM disk (after build completes so RAM never overlaps
    # with swiftc).
    list_cmd = [
        "/bin/sh",
        str(run_swiftpm),
        "test",
        "--skip-build",
        "--only-use-versions-from-resolved-file",
        "--disable-swift-testing",
        *debug_args,
        "list",
    ]
    tmp_volume = EphemeralTestTmpDir(
        ramdisk_mb=args.ramdisk_mb,
        require_ramdisk=args.require_ramdisk,
    )

    def _handle_signal(signum: int, _frame) -> None:
        tmp_volume.cleanup()
        raise SystemExit(128 + signum)

    prev_int = signal.signal(signal.SIGINT, _handle_signal)
    prev_term = signal.signal(signal.SIGTERM, _handle_signal)
    try:
        t0 = time.monotonic()
        with concurrent.futures.ThreadPoolExecutor(max_workers=2) as prep_pool:
            mount_fut = prep_pool.submit(tmp_volume.__enter__)
            list_fut = prep_pool.submit(
                subprocess.run,
                list_cmd,
                env=env,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                check=False,
            )
            list_res = list_fut.result()
            mount_fut.result()
        list_seconds = time.monotonic() - t0
        if list_res.returncode != 0:
            print(list_res.stdout, file=sys.stderr, flush=True)
            print(list_res.stderr, file=sys.stderr, flush=True)
            raise RunnerError(f"XCTest enumeration failed (exit {list_res.returncode})")

        discovered = parse_xctest_list(list_res.stdout)
        worker_queues, serial_batches = partition_tests(
            discovered,
            workers=args.workers,
            serial_classes=serial_classes,
            max_arg_bytes=args.max_arg_bytes,
        )

        targets = sorted({target for target, _ in discovered})
        bundles = {target: locate_xctest_bundle(scratch_path, target) for target in targets}
        xctest_executable = resolve_xctest_executable(env, args.xctest_executable)

        print(
            f"run-ci-swift-tests: discovered {len(discovered)} XCTests across {len(targets)} "
            f"target(s) in {list_seconds:.2f}s "
            f"(parallel_workers={len(worker_queues)}, serial_batches={len(serial_batches)})",
            flush=True,
        )

        assert tmp_volume.path is not None
        print(
            f"run-ci-swift-tests: ARKDECK_TEST_TMPDIR={tmp_volume.path} "
            f"(ramdisk={tmp_volume.using_ramdisk})",
            flush=True,
        )
        test_env = env.copy()
        test_env["ARKDECK_SWIFTPM_CACHE_ROOT"] = str(cache_root)
        test_env["ARKDECK_TEST_TMPDIR"] = str(tmp_volume.path)
        test_env["CLANG_MODULE_CACHE_PATH"] = str(module_cache)
        test_env["SWIFTPM_MODULECACHE_OVERRIDE"] = str(module_cache)
        sdkroot = resolve_sdkroot(env)
        if sdkroot:
            test_env["SDKROOT"] = sdkroot

        test_cwd = stable_package if stable_package.is_dir() else repo_root

        # Phase 4 & 5: Parallel batched XCTest execution + Swift Testing queued
        # into the same worker pool so Swift Testing automatically takes the
        # first freed worker slot without adding peak CPU contention or tail
        # wall time. Pass `env` (identical to Phase 1/2) to Swift Testing so
        # SwiftPM's MANIFEST_CACHE environment hash hits cleanly.
        st_cmd = [
            "/bin/sh",
            str(run_swiftpm),
            "test",
            "--skip-build",
            "--only-use-versions-from-resolved-file",
            "--disable-xctest",
            "--enable-swift-testing",
            *debug_args,
        ]

        def _run_swift_testing() -> tuple[subprocess.CompletedProcess[str], float]:
            t_st = time.monotonic()
            proc = subprocess.run(
                st_cmd,
                env=env,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
                check=False,
            )
            return proc, time.monotonic() - t_st

        t_par = time.monotonic()
        parallel_results: list[BatchResult] = []
        pool_workers = max(1, len(worker_queues))
        with concurrent.futures.ThreadPoolExecutor(max_workers=pool_workers) as pool:
            xctest_futures = [
                pool.submit(
                    _run_worker_queue,
                    queue,
                    xctest_executable=xctest_executable,
                    bundles=bundles,
                    cwd=test_cwd,
                    env=test_env,
                )
                for queue in worker_queues
            ]
            st_future = pool.submit(_run_swift_testing)
            for fut in concurrent.futures.as_completed(xctest_futures):
                parallel_results.extend(fut.result())
            st_res, st_seconds = st_future.result()
        parallel_seconds = time.monotonic() - t_par

        parallel_results.sort(key=lambda r: (r.batch.worker_id, r.batch.target))
        for res in parallel_results:
            s = res.summary
            status = (
                f"executed={s.executed}, skipped={s.skipped}, failures={s.failures}"
                if s
                else "NO-SUMMARY"
            )
            print(
                f"  worker-{res.batch.worker_id} [{res.batch.target}]: "
                f"rc={res.returncode}, {status}, wall={res.duration_seconds:.2f}s",
                flush=True,
            )

        st_count = parse_swift_testing_count(st_res.stdout)
        if st_res.returncode != 0 or st_count <= 0:
            print("\n=== FAILED Swift Testing run ===", file=sys.stderr, flush=True)
            print(st_res.stdout, file=sys.stderr, flush=True)
        else:
            print(
                f"  swift-testing: rc=0, executed={st_count}, wall={st_seconds:.2f}s",
                flush=True,
            )

        # Phase 6: Serial timing-sensitive classes (ViewerScalePerformanceTests).
        t_ser = time.monotonic()
        serial_results: list[BatchResult] = []
        for batch in serial_batches:
            res = _run_batch(
                batch,
                xctest_executable=xctest_executable,
                bundle_path=bundles[batch.target],
                cwd=test_cwd,
                env=test_env,
            )
            serial_results.append(res)
            s = res.summary
            status = (
                f"executed={s.executed}, skipped={s.skipped}, failures={s.failures}"
                if s
                else "NO-SUMMARY"
            )
            print(
                f"  serial [{batch.target}]: rc={res.returncode}, {status}, "
                f"wall={res.duration_seconds:.2f}s",
                flush=True,
            )
        serial_seconds = time.monotonic() - t_ser

        all_results = [*parallel_results, *serial_results]
        executed_xctest, skipped_xctest, executed_st = _build_and_validate_summary(
            len(discovered), all_results, st_res.returncode, st_count
        )

        slowest_all = sorted(
            (item for res in all_results for item in res.slowest_cases),
            reverse=True,
        )[:10]
        if slowest_all:
            print("run-ci-swift-tests: slowest XCTest cases:", flush=True)
            for secs, name in slowest_all:
                print(f"  {secs:6.2f}s  {name}", flush=True)

        total_seconds = time.monotonic() - overall_start
        print(
            f"run-ci-swift-tests: PASS total={executed_xctest + executed_st} "
            f"(xctest={executed_xctest}, skipped={skipped_xctest}, "
            f"swift_testing={executed_st}) | "
            f"build={build_seconds:.1f}s list={list_seconds:.1f}s "
            f"parallel={parallel_seconds:.1f}s swift_testing={st_seconds:.1f}s "
            f"serial={serial_seconds:.1f}s total={total_seconds:.1f}s",
            flush=True,
        )
        return 0
    finally:
        tmp_volume.cleanup()
        signal.signal(signal.SIGINT, prev_int)
        signal.signal(signal.SIGTERM, prev_term)


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except RunnerError as error:
        print(f"run-ci-swift-tests: ERROR: {error}", file=sys.stderr, flush=True)
        raise SystemExit(1)
