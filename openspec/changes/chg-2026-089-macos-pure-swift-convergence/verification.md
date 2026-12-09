# Verification — CHG-2026-089

> Change:CHG-2026-089-macos-pure-swift-convergence@r1

## Acceptance criteria

| ID | Criterion | Verification method |
| --- | --- | --- |
| MPS-AC-1 | `apple/ArkDeckApp/`, `docs/design/arkdeck-ds/`, and `.design-sync/` have 0 lines changed vs `origin/main` | `git diff origin/main -- apple/ArkDeckApp/ docs/design/arkdeck-ds/ .design-sync/` |
| MPS-AC-2 | Zero Rust / Cargo / Windows / Linux target residue in repository (`rust/`, `windows/`, `Cargo.*`, `*.rs`, `*.csproj`, `*.slnx`, `ARKTRACE_RUST_XCFRAMEWORK`, `openspec/platforms/{windows,linux}`) | File tree and grep audit |
| MPS-AC-3 | Pure Swift package builds all libraries, `arkdeck` CLI, and `arkdeck-agentd` daemon without Rust; Xcode `build-for-testing` compiles `ArkDeck.app` and UI tests | `sh apple/Packages/ArkDeckKit/Scripts/run-swiftpm.sh build` and `sh hack/ci/run-xcodebuild.sh` |
| MPS-AC-4 | All Swift tests (core, client, trace, contract, restored runtime/daemon/CLI), Python CI/catalog/release/SDD tests, and `sh hack/check-sdd.sh` pass | Targeted local suites + PR CI (`guard`, `swift`) |
| MPS-AC-5 | Safety invariants (`POL-*`), `CHG-2026-064` (`ArkDeckHarness`/model ban), and App/Runtime isolation (`ArkDeck.app` links only `ArkDeckClientKit`, `ArkDeckCore`, `ArkDeckTraceAdapter`) remain enforced | `ArchitectureBoundaryContractTests` + runtime security tests |

## Local targeted checks

- `git diff origin/main -- apple/ArkDeckApp/ docs/design/arkdeck-ds/ .design-sync/` — exit 0, empty output (0 lines changed; MPS-AC-1 verified).
- `test ! -e rust && test ! -e windows` and forbidden file scan (`Cargo.toml`, `Cargo.lock`, `rust-toolchain.toml`, `*.rs`, `*.csproj`, `*.slnx`) — exit 0, 0 matches; toolchain grep across `hack/`, `justfile`, `.github/workflows/`, `apple/` confirmed 0 invocations of `cargo`, `rustc`, `rustup`, or `ARKTRACE_RUST_XCFRAMEWORK` (only 4 negative contract-test assertions preventing reintroduction; MPS-AC-2 verified).
- `sh apple/Packages/ArkDeckKit/Scripts/run-swiftpm.sh build` — exit 0, produced pure-Swift libraries plus `arkdeck` and `arkdeck-agentd` executables with zero Rust/Cargo dependencies (MPS-AC-3 verified).
- `sh hack/ci/run-xcodebuild.sh` — exit 0 (`** TEST BUILD SUCCEEDED **`, macOS arm64 `ArkDeck.app` and `ArkDeckHDCUITests` build-for-testing, linking only `ArkDeckCore`, `ArkDeckClientKit`, `ArkDeckTraceAdapter`, and pure-Swift `ArkTrace`; MPS-AC-3, MPS-AC-5 verified).
- `sh apple/Packages/ArkDeckKit/Scripts/run-swiftpm.sh test --parallel --num-workers 8` — exit 0, 2,362/2,362 XCTests + 315/315 Swift Testing tests across 40 suites passed (2,677 total, 0 failures; covers `ArkDeckCoreTests`, `ArkDeckClientKitTests`, `ArkDeckTraceAdapterTests`, `ArkDeckContractTests` including `ArchitectureBoundaryContractTests`, migrated `test/fixtures/` oracle tests, and restored Runtime/Daemon/CLI tests; MPS-AC-4, MPS-AC-5 verified).
- Python, catalog, token, and SDD gates — exit 0:
  - `python3 hack/ci/test_plan.py` (46/46 OK)
  - `python3 hack/ci/test_cache_scope.py` (7/7 OK)
  - `python3 hack/ci/test_run_xcodebuild.py` (40/40 OK)
  - `python3 hack/ci/test_agent_pr.py` (16/16 OK)
  - `python3 hack/ci/test_event_checkout.py` (2/2 OK)
  - `python3 hack/release/test_build_macos_release.py` (40/40 OK)
  - `python3 hack/release/release_version.py check` (`0.1.0 (5) in lockstep`)
  - `python3 apple/Packages/ArkDeckKit/Scripts/test_run_swiftpm.py` (13/13 OK)
  - `python3 apple/Packages/ArkDeckKit/Scripts/generate-clientkit-models.py --check` (OK)
  - `python3 apple/Packages/ArkDeckKit/Scripts/test_generate_clientkit_models.py` (4/4 OK)
  - `python3 hack/tests/test_agent_pr_workflow.py` (12/12 OK)
  - `python3 hack/tests/test_agent_pr_identity.py` (OK)
  - `python3 hack/tests/test_sdd_runtime_entry.py` (OK)
  - `python3 -m unittest discover -s hack/bench -t hack -p 'test_*.py'` (277/277 OK, 12 Windows-only skipped)
  - `.venv-sdd/bin/python3 -m unittest hack/catalog_gen/test_generate.py hack/tests/test_check_sdd.py` (115/115 OK)
  - `.venv-sdd/bin/python3 hack/catalog_gen/generate.py --check` (OK)
  - `cd tools/experiments && python3 -m unittest discover -s gj_record -t . && python3 -m unittest discover -s host_loop -t .` (107/107 + 588/588 OK)
  - `node docs/design/arkdeck-ds/scripts/check-tokens.mjs` (OK)
  - `sh hack/check-sdd.sh` (`check_union_merge: ok`, `0 error(s), 0 warning(s), 121 acceptance IDs`)
- Not executed locally:
  - Interactive `sh hack/ci/run-ui-tests.sh` (drives live macOS window server and keyboard; `ArkDeckHDCUITests` compiled cleanly in `run-xcodebuild.sh` and runs on `swift-slow-lanes.yml` / manual local runs).
  - `npm --prefix docs/design/arkdeck-ds test` (`docs/design/arkdeck-ds/node_modules` not installed locally; runs in GitHub CI `swift-ci.yml` `plan` job after `npm ci`).

## CI

- Branch `agent/macos-pure-swift-convergence` (containing ordered layer commits `TASK-MPS-001` through `TASK-MPS-005`) prepared for PR creation and GitHub CI (`guard` and `swift` required status checks).
- Note: `PLATFORM-MACOS` remains `needsReverification` until real-device acceptance passes on the merged pure-Swift runtime.
