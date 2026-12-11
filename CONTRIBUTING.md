# Contributing to ArkDeck

Thanks for helping improve ArkDeck. Please read the [Code of Conduct](CODE_OF_CONDUCT.md)
before participating.

ArkDeck enforces its architecture boundaries, typed operation contracts, runtime safety
invariants, generator lockstep, and source-redaction rules directly through compiler
checks, contract tests, and repository lints rather than specification ceremony.

## Setup

See [README.md](README.md#building-from-source) for requirements:

- macOS 27 on Apple silicon and Xcode 27.0 (Swift 6.4) for the desktop app, Swift runtime, daemon, and CLI
- Python 3, for repository scripts and contract lints (`sh hack/bootstrap-repo.sh` sets up `.venv-repo` once per machine)
- an OpenHarmony `hdc` executable only when talking to a real device

## Build, test, and lint

From the repository root:

```bash
just build                       # Swift package (App libraries, Runtime, arkdeck-agentd, arkdeck CLI)
just test                        # Full Swift package tests
just test-swift <TestClass>      # Targeted Swift test class
just build-app                   # macOS app build-for-testing
just lint                        # Repository contract, zero-drift, version lockstep, and hygiene lint
just ci                          # Path-aware local CI plan (same logic as GitHub CI)
```

Equivalent commands without `just`:

```bash
sh apple/Packages/ArkDeckKit/Scripts/run-swiftpm.sh build
sh apple/Packages/ArkDeckKit/Scripts/run-swiftpm.sh test --filter <TestClass>
sh hack/ci/run-xcodebuild.sh
sh hack/check-repo.sh
```

When modifying inputs with checked-in generated outputs, update them in the same commit:

- Catalog (`catalog/**`, `hack/catalog_gen/**`): `python3 hack/catalog_gen/generate.py --write` and `python3 hack/catalog_gen/test_generate.py`
- Control-plane schemas (`apple/Packages/ArkDeckKit/Contracts/control-protocol.json`, `api/control/methods/**`):
  `python3 apple/Packages/ArkDeckKit/Scripts/generate-clientkit-models.py --write` and
  `python3 apple/Packages/ArkDeckKit/Scripts/test_generate_clientkit_models.py`
- Release version (`hack/release/release-version.json`): `python3 hack/release/release_version.py check`

## Pull requests

1. Branch from the latest `main`. For agent-drafted branches, use `agent/<short-topic>`
   (not `agent/host-loop/**`) and include `Stack-Base: main` when targeting `main`.
2. Push the branch; [`.github/workflows/agent-pr.yml`](.github/workflows/agent-pr.yml)
   opens and updates `agent/**` pull requests automatically.
3. Write the title and body in English using [`.github/PULL_REQUEST_TEMPLATE.md`](.github/PULL_REQUEST_TEMPLATE.md).
4. Protected `main` requires the status checks `guard` (`repo-guard.yml`) and `swift`
   (`swift-ci.yml`), followed by maintainer rebase merge (linear history only).

## Secrets and device data

Do not commit serial numbers, connect keys, machine names, account names, workstation
home-directory paths, or credentials (`sh hack/check-repo.sh` scans tracked files and
fails closed on violations). Report vulnerabilities privately per [SECURITY.md](SECURITY.md).

## License

By contributing, you agree that your contributions are licensed under the
[MIT License](LICENSE).
