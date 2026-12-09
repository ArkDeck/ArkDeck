---
id: CHG-2026-089-macos-pure-swift-convergence
revision: 1
status: proposed
class: platform
core_change_level: none
owner: lvye
core_baseline: CORE-3.0.0
platforms: [macos]
---

# CHG-2026-089 — Converge ArkDeck to pure macOS and pure Swift architecture

## Maintainer decision

ArkDeck drops cross-platform support (Windows and Linux) and converges exclusively on macOS with a pure Swift architecture:

- `ArkDeck.app` (SwiftUI macOS App) + `ArkDeckClientKit` + `ArkDeckCore` + `ArkDeckTraceAdapter`;
- Pure Swift Runtime, providers, storage, launchd agent, daemon (`arkdeck-agentd`), and CLI (`arkdeck`) in `apple/Packages/ArkDeckKit/`;
- Complete removal of `rust/`, `windows/`, Cargo/Rust toolchains, Rust helper packagers, ArkTrace Rust XCFramework hooks, and Windows/Linux platform profiles and CI lanes.

This change supersedes and rejects `CHG-2026-074-shared-rust-runtime-core` (shared Rust runtime core) and `CHG-2026-078-windows-hdc-registration` (Windows HDC registration). It also retires the optional Rust native runtime hook in `ArkDeckTraceAdapter` introduced by `CHG-2026-088-arktrace-native-consumer`, retaining pure Swift `ArkTrace` (`ArkTraceAppSupport`, `ArkTraceCore`, `ArkTraceRuntime`).

> **This file does not approve itself.** Maintainer review and merge into protected `main` constitute approval.

## Four-category declaration

This is a `platform` class change. It publishes no new Catalog operation, introduces no new provider ID or device profile, and makes zero changes to destructive admission policy, Safety invariants (`openspec/constitution.md` `POL-*`), Core Requirements, or Acceptance Scenarios (`core_change_level: none`).

## Preserved invariants and boundaries

1. **Safety invariants unchanged**: all `POL-*` clauses in `openspec/constitution.md`, `catalog/` typed-operation admission, exact target/device identity binding, three-phase `RuntimeCapability` (`preauthorize` / `consume` / `recordOutcome`), intent journal discipline, and `POL-RECOVERY-001` mechanical proof requirements remain unchanged.
2. **No in-process decision plane (`CHG-2026-064`)**: `ArkDeckHarness` and all model gateway/completion surfaces remain permanently forbidden.
3. **Strict App / Runtime boundary**: `ArkDeck.app` links and imports only `ArkDeckClientKit`, `ArkDeckCore`, and `ArkDeckTraceAdapter`, communicating with `arkdeck-agentd` solely via signed XPC (`com.arkdeck.agentd`). Direct linking or importing of `ArkDeckWorkflows`, `ArkDeckStorage`, `ArkDeckAgentDaemon`, or other Runtime layers into `ArkDeck.app` remains forbidden.
4. **Zero UI regression**: `apple/ArkDeckApp/`, `docs/design/arkdeck-ds/`, and `.design-sync/` remain byte-identical (0-line diff); `ArkDeckCore` and `ArkDeckClientKit` remain at `HEAD` semantics and public API, with the restored Swift Runtime upgraded one-way to satisfy all `HEAD` protocols, catalog operations, and UI requirements.
5. **External ArkForge protocol boundary**: `arkforged` (distributed as external `ArkForge.bundle`) remains the sole RockUSB lowering authority; product Swift code consumes ArkForge via its pinned SwiftPM SDK (`ArkForgeProtocol` / `ArkForgeClient`) without introducing Rust or Cargo into the ArkDeck repository.

## Stacked delivery layers

- **Layer 1 (`TASK-MPS-001`)**: OpenSpec platform convergence (`CHG-2026-089`, `project.md`, `config.yaml`, `core-portability.md`, `PLATFORM-PROFILES.lock.yaml`, macOS profile; delete `openspec/platforms/{windows,linux}`), update `docs/ArchitectureRules.md` and `ArchitectureBoundaryContractTests.swift`.
- **Layer 2 (`TASK-MPS-002`)**: Restore deleted Swift Runtime/Daemon/CLI modules and tests from `32db20b10~1`, adapt to Swift 6.4 / macOS 27 / `HEAD` `ArkDeckCore`, and pin `ArkForge` SwiftPM SDK (`7acffa36dee527e9b2679b93d922cde54c369971`).
- **Layer 3 (`TASK-MPS-003`)**: Port all macOS backend increments from `32db20b10..HEAD` (control-plane methods for latest macOS UI, packaging image checks/locks, flash/recovery increments, storage/transport fixes, and all current `catalog/operations/**` and `api/control/methods/**`) into the Swift Runtime & CLI.
- **Layer 4 (`TASK-MPS-004`)**: Switch macOS helper packaging and release DMG builder to Swift-built `arkdeck` / `arkdeck-agentd`, remove Rust helper scripts and `ArkTrace` optional Rust XCFramework hooks (`ARKTRACE_RUST_XCFRAMEWORK`), and update `FacadeRollbackUITests.swift` for the Swift daemon installation path.
- **Layer 5 (`TASK-MPS-005`)**: Migrate any shared test fixtures out of `rust/tests/fixtures/**`, move contract validation out of `rust/scripts/`, physically delete `rust/`, `windows/`, and `docs/rust/`, remove Rust/Windows/Linux CI lanes while preserving required `guard` and `swift` checks, and update build/docs entrypoints (`justfile`, `AGENTS.md`, `CONTRIBUTING.md`, `README*.md`, `.gitignore`, `.gitattributes`).

## Scope (Requirements / AC)

- Core Requirements and Acceptance Scenarios: unchanged (`CORE-3.0.0`, 121 ACs).
- Platform disposition: `PLATFORM-MACOS` remains `needsReverification` (`last_verified: null`) until real-device acceptance passes on the converged pure-Swift Runtime; `PLATFORM-WINDOWS` and `PLATFORM-LINUX` are removed.

## Safety, privacy, and compatibility

- No relaxation of `POL-HDC-001`, `POL-TARGET-001`, `POL-WORKFLOW-001`, `POL-RECOVERY-001`, `POL-MODE-001`, `POL-STORAGE-001`, `POL-ARTIFACT-001`, `POL-SAFETY-001`, `POL-PRIVACY-001`, or `POL-AGENT-002`.
- Single-v1 wire contracts (`api/control/**`) and single-v1 durable storage schemas remain unchanged.
- Rollback: revert the stacked convergence PRs in reverse order prior to release; no user data format migration is introduced.
