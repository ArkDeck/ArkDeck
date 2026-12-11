# `api/` — language-neutral contracts

Derived from what the Swift implementation does, checked against it by contract
tests, and read by generators rather than restated in prose.

| Directory | Contract | Fact source and gate |
| --- | --- | --- |
| `control/methods/` | one typed schema per control-plane method of the current protocol (`apple/Packages/ArkDeckKit/Contracts/control-protocol.json`) | frames recorded from the Swift daemon; `ControlMethodSchemaContractTests` (see `control/README.md`) |
| `integrations/openharmony/` | pinned HDC and trace probe registries and golden fixtures | `HDCProbeRegistryContractTests`, `HDCDeviceObservationRegistryContractTests`, `HDCSupervisorObservationRegistryContractTests`, `TraceAdapterGoldenTests` |

`api/` holds data only. Method schemas and integration probe registries live
beside `contracts/`, the machine-contract bundle (journal, manifest, capability
ledger, CLI schemas, app surface coverage). The method set, protocol version,
contract identity, and operation catalog remain stated once in their registries
(`apple/Packages/ArkDeckKit/Contracts/control-protocol.json`, `catalog/`).
