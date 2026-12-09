# Tasks — CHG-2026-089

## TASK-MPS-001 — Converge OpenSpec platform governance and Swift architecture rules

- Status:done
- Objective: create `CHG-2026-089`, supersede `CHG-2026-074` and `CHG-2026-078`, converge OpenSpec target platforms to `macos` only, and update `docs/ArchitectureRules.md` and `ArchitectureBoundaryContractTests.swift` to permit the layered pure-Swift Runtime/Daemon/CLI modules while keeping `CHG-2026-064` and App boundary prohibitions enforced.
- Scope: `openspec/changes/chg-2026-089-macos-pure-swift-convergence/**`, `openspec/changes/chg-2026-074-shared-rust-runtime-core/proposal.md`, `openspec/changes/chg-2026-078-windows-hdc-registration/proposal.md`, `openspec/config.yaml`, `openspec/project.md`, `openspec/architecture/core-portability.md`, `openspec/platforms/**`, `docs/ArchitectureRules.md`, `apple/Packages/ArkDeckKit/Tests/ArkDeckContractTests/ArchitectureBoundaryContractTests.swift`.
- Allowed paths: OpenSpec platform/change docs, `docs/ArchitectureRules.md`, `apple/Packages/ArkDeckKit/Tests/ArkDeckContractTests/ArchitectureBoundaryContractTests.swift`.
- Dependencies: maintainer authorization for macOS-only pure Swift convergence.
- Verification: `sh hack/check-sdd.sh`, Python SDD contract tests, and `ArchitectureBoundaryContractTests`.
- Stop conditions: any weakening of `openspec/constitution.md` invariants, `CHG-2026-064` boundaries, or `apple/ArkDeckApp/` diffs.

## TASK-MPS-002 — Restore deleted Swift Runtime, Daemon, and CLI modules from 32db20b10~1

- Status:ready
- Objective: extract only the deleted backend Swift modules and test fixtures from `32db20b10~1` into `apple/Packages/ArkDeckKit/` without overwriting `HEAD` `ArkDeckCore`, `ArkDeckClientKit`, `ArkDeckTraceAdapter`, or `apple/ArkDeckApp/`; adapt to Swift 6.4 / macOS 27 and current `ArkDeckCore` types; connect pinned `ArkForge` SwiftPM SDK without Cargo.
- Scope: `apple/Packages/ArkDeckKit/Package.swift`, `apple/Packages/ArkDeckKit/Package.resolved`, `apple/ArkDeck.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`, restored `Sources/**`, `LaunchAgents/**`, `Tests/**`, and contract/auto-update pin tests.
- Allowed paths: `apple/Packages/ArkDeckKit/**`, `apple/ArkDeck.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`, `openspec/changes/chg-2026-089-macos-pure-swift-convergence/**`.
- Dependencies: `TASK-MPS-001`.
- Verification: `sh apple/Packages/ArkDeckKit/Scripts/run-swiftpm.sh build` and targeted Swift contract/unit tests; zero diff in `apple/ArkDeckApp/`.
- Stop conditions: overwriting `HEAD` `ArkDeckCore`/`ArkDeckClientKit`/`ArkDeckApp`, reintroducing `ArkDeckHarness`, or adding Rust/Cargo dependencies.

## TASK-MPS-003 — Port 32db20b10..HEAD macOS backend capabilities to Swift Runtime and CLI

- Status:ready
- Objective: audit non-Windows commits in `32db20b10..HEAD` and port all missing macOS control-plane methods, catalog operations, flash/recovery increments, ArkForge maintenance/recommission logic, image verification/locking, and storage/transport fixes into the Swift Runtime and CLI so the backend aligns 100% with `HEAD` UI, `ArkDeckClientKit`, `catalog/operations/**`, and `api/control/methods/**`.
- Scope: restored Swift Runtime/Daemon/CLI modules and tests in `apple/Packages/ArkDeckKit/**`.
- Allowed paths: `apple/Packages/ArkDeckKit/**`, `openspec/changes/chg-2026-089-macos-pure-swift-convergence/**`.
- Dependencies: `TASK-MPS-002`.
- Verification: full SwiftPM test suite covering control-plane methods, catalog operations, flash/recovery, and storage/transport regressions; zero diff in `apple/ArkDeckApp/`.
- Stop conditions: downgrading or altering `HEAD` `ArkDeckApp`, `ArkDeckClientKit` public surface, or relaxing `POL-RECOVERY-001` / capability admission invariants.

## TASK-MPS-004 — Switch macOS packaging pipeline to Swift helpers and remove ArkTrace Rust hooks

- Status:ready
- Objective: update macOS helper packaging and release DMG builder to package Swift-built `arkdeck` and `arkdeck-agentd`; delete Rust helper scripts and `hack/ci/installed_rust_ui.py`; update `FacadeRollbackUITests.swift`; remove `ARKTRACE_RUST_XCFRAMEWORK` / `ArkTraceRustRuntime` hooks from `Package.swift`, `ArkDeckTraceAdapter`, and `hack/ci/`.
- Scope: `apple/Packages/ArkDeckKit/Distribution/macOS/**`, `hack/release/**`, `hack/ci/**`, `apple/ArkDeckAppUITests/AppShell/FacadeRollbackUITests.swift`, `apple/Packages/ArkDeckKit/Package.swift`, `apple/Packages/ArkDeckKit/Sources/ArkDeckTraceAdapter/**`, `apple/Packages/ArkDeckKit/Tests/ArkDeckTraceAdapterTests/**`.
- Allowed paths: `apple/Packages/ArkDeckKit/**`, `apple/ArkDeckAppUITests/AppShell/FacadeRollbackUITests.swift`, `hack/release/**`, `hack/ci/**`, `openspec/changes/chg-2026-089-macos-pure-swift-convergence/**`.
- Dependencies: `TASK-MPS-003`.
- Verification: `hack/release/test_build_macos_release.py`, `hack/ci/test_run_xcodebuild.py`, `sh hack/ci/run-xcodebuild.sh`, and `ArkDeckTraceAdapterTests`.
- Stop conditions: touching `apple/ArkDeckApp/`, changing `ArkDeckTraceBootstrap` public API for `ArkDeckApp`, or keeping `ARKTRACE_RUST_XCFRAMEWORK` hooks.

## TASK-MPS-005 — Remove rust/ and windows/ trees and finalize contracts, CI, and documentation

- Status:ready
- Objective: migrate any Swift-referenced fixtures out of `rust/tests/fixtures/**`; consolidate contract checks into `hack/catalog_gen/`, `apple/Packages/ArkDeckKit/Scripts/`, Swift `ArkDeckContractTests`, and `hack/check-sdd.sh`; delete `rust/`, `windows/`, `docs/rust/`, and Rust/Windows/Linux workflows and scripts; update `hack/ci/plan.py`, remaining GitHub workflows (keeping `guard` and `swift` required checks intact), `justfile`, `AGENTS.md`, `CONTRIBUTING.md`, `README*.md`, `.gitignore`, and `.gitattributes`.
- Scope: repository-wide cleanup excluding `apple/ArkDeckApp/`, `docs/design/arkdeck-ds/`, and `.design-sync/`.
- Allowed paths: `rust/**`, `windows/**`, `docs/**` (excluding `docs/design/arkdeck-ds/**`), `.github/workflows/**`, `hack/**`, `tools/**`, `api/**`, `openspec/**`, `apple/Packages/ArkDeckKit/**`, root build/docs/git config files.
- Dependencies: `TASK-MPS-004`.
- Verification: zero-diff UI check, zero Rust/Windows residue scan, `run-swiftpm.sh build`, full SwiftPM test suite, `run-xcodebuild.sh`, Python unittest suites, and `sh hack/check-sdd.sh`.
- Stop conditions: any diff under `apple/ArkDeckApp/`, `docs/design/arkdeck-ds/`, or `.design-sync/`; broken `guard` or `swift` workflow contract; or remaining `.rs`/`.csproj`/`Cargo.toml` files.
