# ArkDeck

Executable rules live in code, contracts, lints, and tests — not specification ceremony or prose governance.

- Architecture & boundary checks: `apple/Packages/ArkDeckKit/Tests/ArkDeckContractTests/ArchitectureBoundaryContractTests.swift`
- Operations, contracts & probes: `catalog/`, `api/contracts/`, `api/control/methods/`, `api/integrations/`
- Targeted Swift tests: `sh apple/Packages/ArkDeckKit/Scripts/run-swiftpm.sh test --filter <Class>` (or `just test-swift <Class>`)
- macOS App build: `sh hack/ci/run-xcodebuild.sh` (or `just build-app`)
- Repository contract, zero-drift & hygiene lint: `sh hack/check-repo.sh` (or `just lint`; run `sh hack/bootstrap-repo.sh` once per machine if `.venv-repo` is absent)
- Regenerators (run in the same commit when inputs change):
  - Catalog: `python3 hack/catalog_gen/generate.py --write` + `python3 hack/catalog_gen/test_generate.py`
  - ClientKit models: `python3 apple/Packages/ArkDeckKit/Scripts/generate-clientkit-models.py --write` + `python3 apple/Packages/ArkDeckKit/Scripts/test_generate_clientkit_models.py`
  - Release version check: `python3 hack/release/release_version.py check`
- Branches & CI: push `agent/<topic>` (never `agent/host-loop/**`; include `Stack-Base: main` when targeting `main`); required checks are `guard` (`.github/workflows/repo-guard.yml`) and `swift` (`.github/workflows/swift-ci.yml`).
