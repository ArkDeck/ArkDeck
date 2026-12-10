# Tasks — CHG-2026-090

## TASK-OAH-001 — Register OpenAtom OpenHarmony 7.0-Release macOS HDC 3.2.0f and publish RC build 7

- Status: done
- Objective: Register the official OpenHarmony `7.0-Release` macOS arm64 OpenAtom-signed `hdc 3.2.0f` (`0a37c94164e305dd7ea62ffe395dc4f5a336210d00a3e7f9c97d8f1cc92878c3`) in OpenSpec (`OPENHARMONY-TOOLS@0.9.0`, `INTEGRATION-PROFILES-0.10.0`), `ArkDeckOpenHarmony`, and `ArkDeckWorkflows`, add exact contract coverage, and bump the macOS release build to `0.1.0 (7)` to publish the notarized RC including PR `#2731`.
- In scope:
  - `openspec/changes/chg-2026-090-macos-openatom-hdc-320f/**`
  - `openspec/integrations/openharmony/profile.md`
  - `openspec/integrations/INTEGRATION-PROFILES.lock.yaml`
  - `openspec/platforms/macos/profile.md`
  - `apple/Packages/ArkDeckKit/Sources/ArkDeckOpenHarmony/**`
  - `apple/Packages/ArkDeckKit/Sources/ArkDeckWorkflows/HDCApplicationDiagnosticsFacade.swift`
  - `apple/Packages/ArkDeckKit/Tests/ArkDeckContractTests/**`
  - Lockstep release version bump (`hack/release/release-version.json`, `apple/ArkDeck.xcodeproj/project.pbxproj`, `ArkDeckCLI-Info.plist`, `ArkDeckAgent-Info.plist`)
- **Out of scope**:
  - Modifying any existing `0.2.0`–`0.8.0` golden fixtures, probe registries, or Rockchip Flash loader pins.
  - Any Core Requirement, Acceptance Scenario, Catalog operation, or destructive admission change.
- **Verification**:
  - Targeted Swift contract test suites covering `HDCRegisteredToolIdentity`, `BootstrapToolRegistry`, `HDCCommandlessServerIdentity`, `HDCSupervisorObservationRegistry`, `HDCSupervisorObservability`, `HDCManagedCommandlessStartup`, and `DeviceProvider`.
  - `python3 hack/release/release_version.py check` and `sh hack/check-sdd.sh`.
  - PR CI (`guard`, `swift` across all shards and `app-build`).
