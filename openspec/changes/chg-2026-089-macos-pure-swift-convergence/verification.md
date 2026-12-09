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

- Pending execution per layer (updated as each stacked PR completes).

## CI

- Pending PR creation and CI runs for stacked layers 1..5.
- Note: `PLATFORM-MACOS` remains `needsReverification` until real-device acceptance passes on the merged pure-Swift runtime.
