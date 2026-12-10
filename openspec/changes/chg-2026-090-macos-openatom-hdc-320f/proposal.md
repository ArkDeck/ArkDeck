---
id: CHG-2026-090-macos-openatom-hdc-320f
revision: 1
status: approved
class: integration
core_change_level: none
owner: lvye
core_baseline: CORE-3.0.0
platforms: [macos]
---

# CHG-2026-090 — Register Official OpenHarmony 7.0-Release OpenAtom-Signed macOS HDC 3.2.0f

## Maintainer decision

Register the official OpenHarmony `7.0-Release` macOS arm64 `hdc` (`Ver: 3.2.0f`, signed by `Developer ID Application: OpenAtom Foundation (RVSQZNHQM5)` with Hardened Runtime, executable SHA-256 `0a37c94164e305dd7ea62ffe395dc4f5a336210d00a3e7f9c97d8f1cc92878c3`) as an additive macOS HDC executable identity under `OPENHARMONY-TOOLS@0.9.0` / `INTEGRATION-PROFILES-0.10.0`, without altering or weakening any existing `3.2.0d` (`OPENHARMONY-TOOLS@0.3.0`) or DevEco Studio `3.2.0f` (`OPENHARMONY-TOOLS@0.5.0`/`0.6.0`) pins.

> Maintainer explicitly approved this integration registration in session (2026-12-10, Option B) so a macOS host without a Huawei-ID-gated DevEco Studio installation can run `arkdeck-agentd` with the official public OpenHarmony `7.0-Release` macOS arm64 SDK `hdc` binary. Maintainer merge into protected `main` constitutes final approval.

## Four-category declaration

This is an `integration` class change adding one reviewed macOS HDC tool tuple (`OPENHARMONY-TOOLS@0.9.0`). It publishes no new Catalog operation, adds no new provider ID or device profile, and makes zero changes to destructive admission policy, Safety invariants (`openspec/constitution.md` `POL-*`), Core Requirements, or Acceptance Scenarios (`core_change_level: none`).

## Measured executable and read-only host probe facts

- **Source archive**: `https://repo.huaweicloud.com/openharmony/os/7.0-Release/L2-SDK-MAC-M1-PUBLIC.tar.gz` (SHA-256 `df46e398b391d3406d1eb05e7322c5874f6bf6821e93b1211b36cfcf7a0bbf6f`), entry `sdk/packages/ohos-sdk/darwin/toolchains-darwin-arm64-26.0.0.38-Beta.zip`.
- **Executable**: `hdc` (thin `arm64`, 6,466,048 bytes, `Developer ID Application: OpenAtom Foundation (RVSQZNHQM5)`, Hardened Runtime `0x10000`, SHA-256 `0a37c94164e305dd7ea62ffe395dc4f5a336210d00a3e7f9c97d8f1cc92878c3`).
- **Sibling dependency**: `@rpath/libusb_shared.dylib` (192,016 bytes, SHA-256 `4268da1480ee6950696fd102cedb5627bcdbb6a2928233133460a3dbe6a254c1`, matching the existing `hdc-sibling-libusb/1` bootstrap layout).
- **Measured read-only probes on `127.0.0.1:8710`** (against a self-started foreground `-s 127.0.0.1:8710 -m` server, subsequently stopped):
  - `hdc -v`: `Ver: 3.2.0f\n` (12 bytes, SHA-256 `baa9ba964655552c91af6af899d137d1472fe6adad853cd05602f968b0b00f93`).
  - `hdc -s 127.0.0.1:8710 checkserver`: `Client version:Ver: 3.2.0f, server version:Ver: 3.2.0f\n` (55 bytes, SHA-256 `d01952a5bcf4d4c536ce828b3a06c42364153ba6131fa13dea043ae9e1aa0a52`).
  - `hdc -s 127.0.0.1:8710 list targets -v` (empty managed server, verified across +1s/+2s/+4s): `[Empty]\r\thdc\n` (13 bytes, SHA-256 `b07f8d89ad84621cc882ee4cea92223653c26e20f5110fac35e014bca1df821e`).

## Preserved invariants and boundaries

1. **Exact-digest fail-closed admission preserved**: unregistered `hdc` binaries remain rejected at `BootstrapToolRegistry`, `HDCRegisteredToolIdentity`, `HDCCommandlessServerIdentity`, `HDCSupervisorObservationApplicationSession`, and `HDCDeviceObservationApplicationSession`.
2. **Existing pins untouched**: all `OPENHARMONY-TOOLS@0.2.0` through `@0.8.0` registries, fixtures, SHA-256 closures, and fail-closed vectors remain byte-identical.
3. **Narrow empty sentinel grammar**: only the exact 13-byte `[Empty]\r\thdc\n` verbose empty sentinel is added alongside `[Empty]\r\n` / `[Empty]\n`; residual bare `\r`, double `\r\r\n`, escaped literals, extra columns, or trailing rows remain malformed/unknown.
4. **No hardware acceptance claim**: host-only read-only observation is `repoReadOnlyDiagnostic` (`hardwarePass: false`) and does not modify Rockchip Flash/Loader pins or claim `REAL_DEVICE_PASS`.
