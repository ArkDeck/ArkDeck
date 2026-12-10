# Verification — CHG-2026-090

> Change:CHG-2026-090-macos-openatom-hdc-320f@r1

## Acceptance criteria

| ID | Criterion | Verification method |
| --- | --- | --- |
| OAH-AC-1 | `OPENHARMONY-TOOLS@0.9.0`, `INTEGRATION-PROFILES-0.10.0`, and `openspec/platforms/macos/profile.md` record exact SHA-256 `0a37c94164e305dd7ea62ffe395dc4f5a336210d00a3e7f9c97d8f1cc92878c3`, OpenAtom Team `RVSQZNHQM5`, and measured `[Empty]\r\thdc\n` sentinel without modifying any existing `0.2.0`–`0.8.0` registry/fixture pins | `HDCSupervisorObservationRegistryContractTests` + `sh hack/check-sdd.sh` |
| OAH-AC-2 | `HDCRegisteredToolIdentity`, `HDCCommandlessServerIdentity`, `HDCServerProcessSupervisor`, `HDCSupervisorObservationApplicationSession`, `HDCDeviceObservationApplicationSession`, and `HDCApplicationDiagnosticsFacade` admit `0a37c941...` while rejecting unregistered digests | `BootstrapToolRegistryContractTests`, `HDCManagedCommandlessStartupContractTests`, `HDCSupervisorObservabilityContractTests` |
| OAH-AC-3 | `HDCObservationSemanticParser.parseTargetList` and `HDCDeviceObservationRawFamilyParser.parse` treat exact 13-byte `[Empty]\r\thdc\n` as empty while rejecting `[Empty]\r`, `[Empty]\r\r\n`, escaped literals, and trailing bytes | `DeviceProviderContractTests`, `HDCSupervisorObservabilityContractTests`, `HDCDeviceObservationRegistryContractTests` |
| OAH-AC-4 | Release version copies (`release-version.json`, `project.pbxproj`, `ArkDeckCLI-Info.plist`, `ArkDeckAgent-Info.plist`) stay in lockstep at `0.1.0 (7)` | `python3 hack/release/release_version.py check` |

## Host read-only probe record (`repoReadOnlyDiagnostic`, `hardwarePass: false`)

- Date: 2026-12-10, macOS 27 arm64 host, no board attached, self-started managed server on `127.0.0.1:8710` stopped immediately after probe.
- Archive: `L2-SDK-MAC-M1-PUBLIC.tar.gz` (`7.0-Release`), SHA-256 `df46e398b391d3406d1eb05e7322c5874f6bf6821e93b1211b36cfcf7a0bbf6f` verified against upstream `.sha256`.
- `hdc`: `arm64`, 6,466,048 bytes, `Developer ID Application: OpenAtom Foundation (RVSQZNHQM5)`, Hardened Runtime `0x10000`, SHA-256 `0a37c94164e305dd7ea62ffe395dc4f5a336210d00a3e7f9c97d8f1cc92878c3`.
- `libusb_shared.dylib`: 192,016 bytes, SHA-256 `4268da1480ee6950696fd102cedb5627bcdbb6a2928233133460a3dbe6a254c1`.
- `hdc -v`: 12 bytes `Ver: 3.2.0f\n`, SHA-256 `baa9ba964655552c91af6af899d137d1472fe6adad853cd05602f968b0b00f93`.
- `hdc -s 127.0.0.1:8710 checkserver`: 55 bytes `Client version:Ver: 3.2.0f, server version:Ver: 3.2.0f\n`, SHA-256 `d01952a5bcf4d4c536ce828b3a06c42364153ba6131fa13dea043ae9e1aa0a52`.
- `hdc -s 127.0.0.1:8710 list targets -v` (+1s, +2s, +4s): 13 bytes `[Empty]\r\thdc\n`, SHA-256 `b07f8d89ad84621cc882ee4cea92223653c26e20f5110fac35e014bca1df821e`.
