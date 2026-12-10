<p align="center">
  <strong>English</strong> · <a href="./README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <img src="./apple/ArkDeckApp/Resources/Assets.xcassets/ArkDeckWaveformIcon.imageset/icon_1024x1024.png" width="152" alt="ArkDeck waveform app icon">
</p>

<h1 align="center">ArkDeck</h1>

<p align="center">
  Debug, trace, and flash real OpenHarmony devices from a macOS app, a CLI, or an AI agent.
</p>

<p align="center">
  <a href="https://github.com/ArkDeck/ArkDeck/actions/workflows/swift-ci.yml"><img src="https://github.com/ArkDeck/ArkDeck/actions/workflows/swift-ci.yml/badge.svg" alt="Swift CI"></a>
  <img src="https://img.shields.io/badge/platform-macOS%2027%20Apple%20silicon-blue" alt="Platform: macOS 27 on Apple silicon">
  <img src="https://img.shields.io/badge/toolchain-Xcode%2027.0%20%7C%20Swift%206.4-5f4b8b" alt="Toolchain: Xcode 27.0, Swift 6.4">
  <img src="https://img.shields.io/badge/status-0.1.0%20preview-orange" alt="Status: 0.1.0 preview">
  <a href="./LICENSE"><img src="https://img.shields.io/badge/license-MIT-green" alt="License: MIT"></a>
</p>

ArkDeck is a local-first macOS workbench for real OpenHarmony development boards. A
macOS app, a CLI, and a per-user daemon share one pure-Swift runtime that adopts a
specific device, runs versioned operations from a published catalog, keeps
durable job history, and stores artifacts locally.

Callers never submit raw `hdc` or shell command strings, executable paths,
remote paths, or trusted device facts. They submit a published operation and
typed inputs. The daemon materializes the executable, the argument array, and
provider-owned paths, checks the bound device, and stops when a required fact
is missing or has drifted. AI agents use the same bounded operation surface as
the app and the CLI.

ArkDeck is the main repository of the [ArkDeck organization](https://github.com/ArkDeck).
Two sibling repositories supply parts of the product:

- [ArkForge](https://github.com/ArkDeck/ArkForge) — the flashing mechanics
  (`arkforged`, native RockUSB for the DAYU200 / RK3568) and its Swift protocol
  package, pinned by commit in
  [`apple/Packages/ArkDeckKit/Package.swift`](./apple/Packages/ArkDeckKit/Package.swift).
- [ArkTrace](https://github.com/ArkDeck/ArkTrace) — the pure-Swift trace engine
  and viewer support used by the Trace workspace, pinned by commit in
  [`apple/Packages/ArkDeckKit/Package.swift`](./apple/Packages/ArkDeckKit/Package.swift).

## Contents

- [Status](#status)
- [Features](#features)
- [Architecture](#architecture)
- [Requirements](#requirements)
- [Building from source](#building-from-source)
- [Installing the runtime](#installing-the-runtime)
- [Repository layout](#repository-layout)
- [Documentation](#documentation)
- [Contributing](#contributing)
- [Security](#security)
- [License](#license)

## Status

ArkDeck is an early preview (`0.1.0`) under active development. There are no
tagged releases; build from source.

- macOS 27 on Apple silicon is the only supported target platform.
- Flashing supports one board: the DAYU200 (RK3568).
- Interfaces, catalog schemas, and setup steps may change before a stable release.

Product progress is judged by journeys that must pass on a physical board, not
on mocks or simulators. Their definitions live in
[tools/experiments/gj_record/journeys.py](./tools/experiments/gj_record/journeys.py)
and [docs/design/cli-golden-journey-headless-runbook.md](./docs/design/cli-golden-journey-headless-runbook.md).

## Features

Operations are published in [`catalog/operations/`](./catalog/operations/). The
current catalog covers:

- **Device observation and adoption** — observe HDC and adopt one exact device
  by durable identity instead of whichever device happens to be connected.
- **HAP debugging** — install, start, verify, and clean up HAPs from leased
  artifacts, with optional bounded diagnostics.
- **Diagnostics capture** — HiLog, screenshots and screen sequences, ArkUI
  component trees, traces, and crash records, written to an immutable local
  artifact store.
- **Input automation** — tap, long press, swipe, and keyboard input.
- **Native deployment** — verified, target-bound port forwards and atomic
  deployment of app-owned native libraries with rollback.
- **Flashing** — DAYU200 flashing from a verified image bundle through
  ArkForge, plus full restore, recommissioning, post-flash verification, and
  boot-loop restoration.
- **Analysis** — trace summaries and analysis, HiLog summaries, and crash
  signature extraction.
- **Agent debug loop** — an external agent can analyze artifacts, patch a
  runtime-owned isolated workspace, build, sign, redeploy, and verify. Every
  side effect goes through the same typed admission as any other caller.

These surfaces drive the same runtime:

| Surface | Description |
| --- | --- |
| macOS app | Overview, Flash, Debug, UI Dump, Trace, Device, Diagnostics, and History workspaces, plus per-device detail views. Settings live in the standard Settings window. Communicates with `arkdeck-agentd` over signed XPC through `ArkDeckClientKit`, `ArkDeckCore`, and `ArkDeckTraceAdapter`. |
| `arkdeck` | Pure-Swift CLI for daemon and signing setup, device adoption, operations and jobs, artifacts, agent runs, and bounded debug tasks. |
| `arkdeck-agentd` | Pure-Swift per-user LaunchAgent daemon that owns execution, recovery, and the private XPC/Unix control plane. |

### Design principles

Boards get bricked by ordinary mistakes: a flash aimed at the wrong serial
number, a cleanup that removes the wrong remote directory, a script that keeps
going after a step silently failed. ArkDeck moves that responsibility from the
caller into the runtime:

- Mutating work requires a confirmed, persisted device binding. A transport
  address alone is never treated as an identity.
- Intent is journaled before each external effect, so a daemon crash or restart
  does not lose track of work in flight.
- Destructive work runs under a short-lived, runtime-owned capability tied to
  the exact operation, device, inputs, plan, artifacts, and toolchain.
- When facts are stale or an outcome is unknown, the runtime stops instead of
  guessing.
- Raw artifacts stay on your machine and are immutable once written. Exporting
  anything is an explicit step.

## Architecture

```mermaid
flowchart LR
    APP["macOS app (ArkDeck.app)"] -->|"signed XPC"| DAEMON["arkdeck-agentd (Swift)"]
    CLIENT["CLI (arkdeck) / AI client"] --> DAEMON
    CATALOG["Operation catalog"] --> RUNTIME["Typed Swift runtime"]
    DAEMON --> RUNTIME
    RUNTIME --> PROVIDERS["HDC providers"]
    PROVIDERS --> DEVICE["Bound OpenHarmony device"]
    RUNTIME -->|"plans, single-use permits"| LANE["arkforged — ArkForge flash lane"]
    LANE -->|"native RockUSB"| DEVICE
    RUNTIME --> STORE["Durable jobs, local artifacts"]
```

The entire ArkDeck codebase is pure Swift on macOS under
[`apple/`](./apple/). `ArkDeck.app` links only `ArkDeckClientKit`, `ArkDeckCore`,
and `ArkDeckTraceAdapter`; the runtime, providers, daemon (`arkdeck-agentd`),
and CLI (`arkdeck`) live in their dedicated modules in
[`apple/Packages/ArkDeckKit/`](./apple/Packages/ArkDeckKit/) and are never
linked directly into the GUI app.

Flash execution lives in `arkforged`, a daemon built from the
[ArkForge repository](https://github.com/ArkDeck/ArkForge) and spawned by
`arkdeck-agentd`. ArkDeck decides who may do what to which bound device: it
materializes the plan, signs single-use step permits, answers the daemon's
device-control requests with observations, and never hands over HDC or the
connect key. `arkforged` decides how the authorized plan lands on the device.
RockUSB is implemented natively in that daemon; no vendor flashing tool runs on
the product path.

Module boundaries are enforced in [ArchitectureBoundaryContractTests.swift](./apple/Packages/ArkDeckKit/Tests/ArkDeckContractTests/ArchitectureBoundaryContractTests.swift).

## Requirements

- macOS 27 on Apple silicon
- Xcode 27.0 with Swift 6.4
- Python 3, for the repository scripts and contract checks
- [`just`](https://github.com/casey/just) (optional), for the shortcuts in the root [`justfile`](./justfile)
- an OpenHarmony `hdc` executable and a USB-connected device with first-use
  trust granted, for real-device work

## Building from source

```bash
git clone https://github.com/ArkDeck/ArkDeck.git
cd ArkDeck
```

The root [`justfile`](./justfile) wraps the repository scripts. Run `just` to
list the recipes.

| Task | `just` recipe | Underlying command |
| --- | --- | --- |
| Build the Swift package | `just build-swift` | `sh apple/Packages/ArkDeckKit/Scripts/run-swiftpm.sh build` |
| Build the macOS app | `just build-app` | `sh hack/ci/run-xcodebuild.sh` |
| Test the Swift package | `just test-swift` | `sh apple/Packages/ArkDeckKit/Scripts/run-swiftpm.sh test --parallel` |
| Generated contract checks & SDD guard | `just lint` | see the [`justfile`](./justfile) |
| SDD and catalog consistency | `just sdd` | `sh hack/check-sdd.sh` |
| Print the pinned ArkForge commit | `just pin` | reads `apple/Packages/ArkDeckKit/Package.swift` |
| Path-aware local CI plan | `just ci` | `python3 hack/ci/plan.py --repo-root . --base-revision origin/main --head-revision HEAD --merge-base --include-worktree --run-local` |

Notes:

- `run-swiftpm.sh` mirrors the SwiftPM workspace to a stable cache path outside
  the checkout so incremental builds stay fast across worktrees.
- `just build-app --release` builds a locally signed, optimized arm64 app
  without notarizing or installing it. Set `ARKDECK_XCODE_JOBS` (1–64) to limit
  parallel build tasks on a memory-constrained host.

For app development, you can also open `apple/ArkDeck.xcodeproj` in Xcode and run
the shared `ArkDeck` scheme. This is enough for app work and host-side tests.

## Installing the runtime

The background runtime is the Swift `arkdeck-agentd`, packaged as a signed
`ArkDeckAgent.app` inside `ArkDeckCLI.app` by
[`apple/Packages/ArkDeckKit/Distribution/macOS/build-helpers.sh`](./apple/Packages/ArkDeckKit/Distribution/macOS/build-helpers.sh).
`runtime service install` accepts the helper only when it has the expected
Developer ID, hardened runtime, embedded provisioning profile, and shared
Keychain entitlement. Building and signing it needs team-authorized signing
inputs; see the [headless runtime guide](./apple/Packages/ArkDeckKit/LaunchAgents/README.md).
Flashing a DAYU200 also needs the signed `arkforged` from ArkForge.

With a signed `ArkDeckCLI.app`, install the per-user daemon by naming the
reviewed bundle and tool generations, then check the setup:

```bash
ARKDECK=/absolute/path/to/ArkDeckCLI.app/Contents/MacOS/arkdeck

"$ARKDECK" runtime service install \
  --bundle <bundle-id> --bundle-generation <n> \
  --tool <tool-id> --tool-generation <n>
"$ARKDECK" runtime service status
"$ARKDECK" doctor
"$ARKDECK" operation list
```

Adopt a device after reviewing the candidates. ArkDeck does not guess when the
choice is absent or ambiguous:

```bash
"$ARKDECK" device candidates --output json
"$ARKDECK" target adopt --candidate <key> \
  --observation <id> --observation-generation <generation>
```

See [`api/contracts/cli-command-registry.yaml`](./api/contracts/cli-command-registry.yaml) and [`api/control/methods/target.adopt.json`](./api/control/methods/target.adopt.json).
Workspace setup, local HAP signing, diagnostics, and uninstall are covered in
the headless runtime guide.

## Repository layout

| Path | Contents |
| --- | --- |
| [`apple/`](./apple/) | Xcode project, the SwiftUI macOS app, its UI tests, and the `ArkDeckKit` Swift package (app-side libraries, pure-Swift runtime, providers, `arkdeck-agentd`, and `arkdeck` CLI) |
| [`catalog/`](./catalog/) | Published operations, profiles, and schemas |
| [`api/`](./api/) | Control and recovery contracts |
| [`openspec/`](./openspec/) | Product contracts, safety invariants, and change history |
| [`docs/`](./docs/) | Architecture rules, ADRs, design notes, release design notes, and the archive |
| [`hack/`](./hack/) | Repository checks, CI planner, release pipeline, and tooling |
| [`test/fixtures/`](./test/fixtures/) | Host-side product demos and offline contract fixtures |
| [`tools/experiments/`](./tools/experiments/) | Experiments kept off the product layout; CI still runs `host_loop` and `gj_record` |
| [`.github/`](./.github/) | Workflows, CODEOWNERS, and issue and pull request templates |

## Documentation

- [Architecture boundary contract tests](./apple/Packages/ArkDeckKit/Tests/ArkDeckContractTests/ArchitectureBoundaryContractTests.swift) and [ADRs](./docs/adr/)
- [OpenSpec](./openspec/README.md) — product contracts and change history
- [Headless runtime guide](./apple/Packages/ArkDeckKit/LaunchAgents/README.md)
- [Design notes](./docs/design/)
- [Changelog](./CHANGELOG.md)

## Contributing

Start with [CONTRIBUTING.md](./CONTRIBUTING.md). [AGENTS.md](./AGENTS.md) defines
the agent and maintainer boundary. The safety invariants under
[`openspec/`](./openspec/) are contracts; changes that weaken them are not
merged. Community expectations are in [CODE_OF_CONDUCT.md](./CODE_OF_CONDUCT.md).

## Security

Report vulnerabilities privately, as described in [SECURITY.md](./SECURITY.md).
Do not open a public issue for a security report.

## License

ArkDeck is released under the [MIT License](./LICENSE).
