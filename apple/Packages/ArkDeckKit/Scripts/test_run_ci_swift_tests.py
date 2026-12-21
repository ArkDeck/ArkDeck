#!/usr/bin/env python3
"""Contract tests for the batched SwiftPM CI test runner."""

from __future__ import annotations

import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


SCRIPT_PATH = Path(__file__).with_name("run-ci-swift-tests.py")
SPEC = importlib.util.spec_from_file_location("run_ci_swift_tests", SCRIPT_PATH)
assert SPEC is not None and SPEC.loader is not None
RUNNER = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = RUNNER
SPEC.loader.exec_module(RUNNER)


class RunCISwiftTestsUnitTests(unittest.TestCase):
    def test_parse_xctest_list_valid_and_rejects_empty_or_duplicates(self) -> None:
        raw = "\n".join(
            [
                "",
                "Building for debugging...",
                "ArkDeckCoreTests.CoreSuite/testAlpha",
                "ArkDeckContractTests.Outer.Inner/testBeta",
                "ArkDeckContractTests.ViewerScalePerformanceTests/testLinear",
            ]
        )
        parsed = RUNNER.parse_xctest_list(raw)
        self.assertEqual(
            parsed,
            [
                ("ArkDeckCoreTests", "ArkDeckCoreTests.CoreSuite/testAlpha"),
                ("ArkDeckContractTests", "ArkDeckContractTests.Outer.Inner/testBeta"),
                (
                    "ArkDeckContractTests",
                    "ArkDeckContractTests.ViewerScalePerformanceTests/testLinear",
                ),
            ],
        )
        with self.assertRaises(RUNNER.RunnerError):
            RUNNER.parse_xctest_list("no test lines here\n")
        with self.assertRaises(RUNNER.RunnerError):
            RUNNER.parse_xctest_list(
                "ArkDeckCoreTests.A/testOne\nArkDeckCoreTests.A/testOne\n"
            )

    def test_partition_tests_balances_large_targets_and_isolates_serial_classes(
        self,
    ) -> None:
        discovered = [
            ("ArkDeckCoreTests", f"ArkDeckCoreTests.SmallSuite/test{i}")
            for i in range(4)
        ]
        discovered += [
            ("ArkDeckContractTests", f"ArkDeckContractTests.SlowClass/test{i}")
            for i in range(40)
        ]
        discovered += [
            (
                "ArkDeckContractTests",
                f"ArkDeckContractTests.ViewerScalePerformanceTests/testScale{i}",
            )
            for i in range(3)
        ]

        worker_queues, serial_batches = RUNNER.partition_tests(
            discovered, workers=4, serial_classes=("ViewerScalePerformanceTests",)
        )

        self.assertEqual(len(worker_queues), 4)
        self.assertEqual(len(serial_batches), 1)
        self.assertTrue(serial_batches[0].serial)
        self.assertEqual(len(serial_batches[0].specs), 3)

        # Small target stays in a single batch instead of splitting across 4 xctest launches.
        small_batches = [
            b
            for q in worker_queues
            for b in q
            if b.target == "ArkDeckCoreTests"
        ]
        self.assertEqual(len(small_batches), 1)
        self.assertEqual(len(small_batches[0].specs), 4)

        # Large target splits evenly (10 each) across all 4 workers.
        large_counts = [
            sum(len(b.specs) for b in q if b.target == "ArkDeckContractTests")
            for q in worker_queues
        ]
        self.assertEqual(large_counts, [10, 10, 10, 10])

        # Exact bijection: every discovered spec appears once across parallel + serial.
        all_assigned = [
            spec
            for q in worker_queues
            for b in q
            for spec in b.specs
        ] + [spec for b in serial_batches for spec in b.specs]
        self.assertEqual(sorted(all_assigned), sorted(s for _, s in discovered))

    def test_partition_spreads_heavy_tests_across_distinct_workers(self) -> None:
        heavy = list(RUNNER.HEAVY_XCTEST_SPECS[:4])
        discovered = [("ArkDeckContractTests", s) for s in heavy] + [
            ("ArkDeckContractTests", f"ArkDeckContractTests.FastSuite/test{i}")
            for i in range(40)
        ]
        worker_queues, _ = RUNNER.partition_tests(discovered, workers=4, serial_classes=())
        self.assertEqual(len(worker_queues), 4)
        worker_firsts = [q[0].specs[0] for q in worker_queues]
        self.assertEqual(worker_firsts, heavy)

    def test_partition_chunks_oversized_argument_lists(self) -> None:
        discovered = [
            ("ArkDeckContractTests", f"ArkDeckContractTests.VeryLongClassName/testMethod{i:03d}")
            for i in range(30)
        ]
        worker_queues, serial = RUNNER.partition_tests(
            discovered, workers=2, serial_classes=(), max_arg_bytes=200
        )
        self.assertEqual(serial, [])
        all_batches = [b for q in worker_queues for b in q]
        self.assertGreater(len(all_batches), 2)
        for batch in all_batches:
            arg_bytes = len(",".join(batch.specs).encode("utf-8"))
            self.assertLessEqual(arg_bytes, 200)
        self.assertEqual(
            sorted(s for b in all_batches for s in b.specs),
            sorted(s for _, s in discovered),
        )

    def test_parse_xctest_summary_handles_skips_failures_and_ignores_class_suites(
        self,
    ) -> None:
        output = "\n".join(
            [
                "Test Suite 'SomeClass' passed at 2026-12-21 10:00:00.000.",
                "\t Executed 5 tests, with 0 failures (0 unexpected) in 0.123 (0.125) seconds",
                "Test Suite 'Selected tests' passed at 2026-12-21 10:00:01.000.",
                "\t Executed 5 tests, with 1 test skipped and 0 failures (0 unexpected) in 0.123 (0.125) seconds",
            ]
        )
        summary = RUNNER.parse_xctest_summary(output)
        self.assertEqual(
            summary, RUNNER.XCTestSummary(executed=5, skipped=1, failures=0, unexpected=0)
        )

        failed = "\n".join(
            [
                "Test Suite 'Selected tests' failed at 2026-12-21 10:00:01.000.",
                "\t Executed 1 test, with 1 failure (1 unexpected) in 0.010 (0.012) seconds",
            ]
        )
        self.assertEqual(
            RUNNER.parse_xctest_summary(failed),
            RUNNER.XCTestSummary(executed=1, skipped=0, failures=1, unexpected=1),
        )

        self.assertIsNone(RUNNER.parse_xctest_summary("fatal error: crash before summary\n"))

    def test_locate_xctest_bundle_resolution_and_fail_closed(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            scratch = Path(tmp)
            with self.assertRaises(RUNNER.RunnerError):
                RUNNER.locate_xctest_bundle(scratch, "ArkDeckContractTests")

            legacy = scratch / "debug/ArkDeckKitPackageTests.xctest"
            legacy.mkdir(parents=True)
            self.assertEqual(
                RUNNER.locate_xctest_bundle(scratch, "ArkDeckContractTests"), legacy
            )

            swiftbuild = scratch / "out/Products/Debug/ArkDeckContractTests.xctest"
            swiftbuild.mkdir(parents=True)
            self.assertEqual(
                RUNNER.locate_xctest_bundle(scratch, "ArkDeckContractTests"), swiftbuild
            )

    def test_resolve_cache_root_rejects_relative_and_in_worktree_paths(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp) / "repo"
            repo.mkdir()
            with self.assertRaises(RUNNER.RunnerError):
                RUNNER.resolve_cache_root({"ARKDECK_SWIFTPM_CACHE_ROOT": "relative"}, repo)
            with self.assertRaises(RUNNER.RunnerError):
                RUNNER.resolve_cache_root(
                    {"ARKDECK_SWIFTPM_CACHE_ROOT": str(repo / "inside")}, repo
                )
            outside = Path(tmp) / "outside"
            self.assertEqual(
                RUNNER.resolve_cache_root({"ARKDECK_SWIFTPM_CACHE_ROOT": str(outside)}, repo),
                outside.resolve(),
            )

    def test_sanitize_swiftpm_env_strips_xcrun_shim_injections(self) -> None:
        raw = {
            "HOME": "/Users/runner",
            "DEVELOPER_DIR": "/Applications/Xcode_27.0.app/Contents/Developer",
            "SDKROOT": "/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk",
            "CPATH": "/usr/local/include",
            "LIBRARY_PATH": "/usr/local/lib",
            "MANPATH": "/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk/usr/share/man",
            "__CF_USER_TEXT_ENCODING": "0x1F5:0x0:0x0",
            "__PYVENV_LAUNCHER__": "/usr/bin/python3",
        }
        cleaned = RUNNER.sanitize_swiftpm_env(raw)
        self.assertEqual(
            cleaned,
            {
                "HOME": "/Users/runner",
                "DEVELOPER_DIR": "/Applications/Xcode_27.0.app/Contents/Developer",
            },
        )


class RunCISwiftTestsEndToEndTests(unittest.TestCase):
    def _make_fixture(
        self,
        root: Path,
        *,
        drop_one_xctest: bool = False,
        fail_xctest: bool = False,
        swift_testing_count: int = 12,
    ) -> tuple[Path, Path, Path, Path]:
        repo = root / "repo"
        run_swiftpm = repo / "apple/Packages/ArkDeckKit/Scripts/run-swiftpm.sh"
        run_swiftpm.parent.mkdir(parents=True)
        cache_root = root / "cache"
        (cache_root / "workspace/apple/Packages/ArkDeckKit").mkdir(parents=True)
        (cache_root / "ModuleCache").mkdir(parents=True)
        for target in ("ArkDeckCoreTests", "ArkDeckContractTests"):
            (cache_root / "build/out/Products/Debug" / f"{target}.xctest").mkdir(
                parents=True
            )

        events_log = root / "events.jsonl"

        fake_swiftpm_py = root / "fake_swiftpm.py"
        fake_swiftpm_py.write_text(
            f"""#!/usr/bin/env python3
import json, os, sys
args = sys.argv[1:]
with open({str(events_log)!r}, "a", encoding="utf-8") as fh:
    fh.write(json.dumps({{"tool": "swiftpm", "args": args, "tmpdir": os.environ.get("ARKDECK_TEST_TMPDIR")}}) + "\\n")
if args[:1] == ["build"]:
    sys.exit(0)
if args[:1] == ["test"] and "list" in args:
    print("ArkDeckCoreTests.CoreSuite/testOne")
    print("ArkDeckCoreTests.CoreSuite/testTwo")
    for i in range(20):
        print(f"ArkDeckContractTests.BigSuite/testItem{{i}}")
    print("ArkDeckContractTests.ViewerScalePerformanceTests/testLinear")
    sys.exit(0)
if args[:1] == ["test"] and "--disable-xctest" in args:
    print("Test run with {swift_testing_count} tests in 2 suites passed after 0.010 seconds.")
    sys.exit(0)
sys.exit(99)
""",
            encoding="utf-8",
        )
        run_swiftpm.write_text(
            f'#!/bin/sh\nexec "{sys.executable}" "{fake_swiftpm_py}" "$@"\n',
            encoding="utf-8",
        )
        run_swiftpm.chmod(0o700)

        fake_xctest = root / "fake-xctest"
        fake_xctest.write_text(
            f"""#!{sys.executable}
import json, os, sys
assert sys.argv[1] == "-XCTest", sys.argv
specs = sys.argv[2].split(",")
bundle = sys.argv[3]
with open({str(events_log)!r}, "a", encoding="utf-8") as fh:
    fh.write(json.dumps({{
        "tool": "xctest",
        "specs": specs,
        "bundle": os.path.basename(bundle),
        "tmpdir": os.environ.get("ARKDECK_TEST_TMPDIR"),
        "module_cache": os.environ.get("CLANG_MODULE_CACHE_PATH"),
    }}) + "\\n")
count = len(specs)
if {drop_one_xctest!r} and "ViewerScalePerformanceTests" not in sys.argv[2]:
    count = max(0, count - 1)
failures = 1 if ({fail_xctest!r} and "ViewerScalePerformanceTests" not in sys.argv[2]) else 0
status = "failed" if failures else "passed"
print(f"Test Case '-[{{specs[0]}}]' {{status}} (0.012 seconds).")
print(f"Test Suite 'Selected tests' {{status}} at 2026-12-21 10:00:00.000.")
print(f"\\t Executed {{count}} tests, with {{failures}} failures (0 unexpected) in 0.012 (0.015) seconds")
sys.exit(1 if failures else 0)
""",
            encoding="utf-8",
        )
        fake_xctest.chmod(0o700)
        return run_swiftpm, fake_xctest, cache_root, events_log

    def test_end_to_end_runs_build_parallel_xctest_swift_testing_and_serial_last(
        self,
    ) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            run_swiftpm, fake_xctest, cache_root, events_log = self._make_fixture(root)
            env = os.environ.copy()
            env["ARKDECK_SWIFTPM_CACHE_ROOT"] = str(cache_root)
            proc = subprocess.run(
                [
                    sys.executable,
                    str(SCRIPT_PATH),
                    "--workers",
                    "3",
                    "--ramdisk-mb",
                    "0",
                    "--run-swiftpm",
                    str(run_swiftpm),
                    "--xctest-executable",
                    str(fake_xctest),
                ],
                env=env,
                text=True,
                capture_output=True,
                check=False,
            )
            self.assertEqual(proc.returncode, 0, proc.stdout + "\n" + proc.stderr)
            self.assertIn("PASS total=35 (xctest=23, skipped=0, swift_testing=12)", proc.stdout)

            events = [
                json.loads(line)
                for line in events_log.read_text(encoding="utf-8").splitlines()
            ]
            # First event is single build; second is list; last is serial ViewerScalePerformanceTests.
            self.assertEqual(events[0]["tool"], "swiftpm")
            self.assertEqual(events[0]["args"][0], "build")
            self.assertEqual(events[1]["tool"], "swiftpm")
            self.assertIn("list", events[1]["args"])
            self.assertEqual(events[-1]["tool"], "xctest")
            self.assertEqual(
                events[-1]["specs"],
                ["ArkDeckContractTests.ViewerScalePerformanceTests/testLinear"],
            )
            # Every xctest invocation received ARKDECK_TEST_TMPDIR and CLANG_MODULE_CACHE_PATH.
            for ev in events:
                if ev["tool"] == "xctest":
                    self.assertTrue(ev["tmpdir"])
                    self.assertEqual(
                        ev["module_cache"], str((cache_root / "ModuleCache").resolve())
                    )

    def test_end_to_end_fails_closed_on_missing_count_or_failure_or_zero_swift_testing(
        self,
    ) -> None:
        cases = (
            ("dropped_xctest", {"drop_one_xctest": True}),
            ("failed_xctest", {"fail_xctest": True}),
            ("zero_swift_testing", {"swift_testing_count": 0}),
        )
        for label, kwargs in cases:
            with self.subTest(case=label):
                with tempfile.TemporaryDirectory() as tmp:
                    root = Path(tmp)
                    run_swiftpm, fake_xctest, cache_root, _ = self._make_fixture(
                        root, **kwargs
                    )
                    env = os.environ.copy()
                    env["ARKDECK_SWIFTPM_CACHE_ROOT"] = str(cache_root)
                    proc = subprocess.run(
                        [
                            sys.executable,
                            str(SCRIPT_PATH),
                            "--workers",
                            "2",
                            "--ramdisk-mb",
                            "0",
                            "--run-swiftpm",
                            str(run_swiftpm),
                            "--xctest-executable",
                            str(fake_xctest),
                        ],
                        env=env,
                        text=True,
                        capture_output=True,
                        check=False,
                    )
                    self.assertNotEqual(proc.returncode, 0, f"{label} unexpectedly passed")


if __name__ == "__main__":
    unittest.main(verbosity=2)
