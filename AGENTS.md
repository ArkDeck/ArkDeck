# ArkDeck

Executable rules live in code, contracts, and tests — not prose.

- Safety invariants & specs: `openspec/constitution.md`, `openspec/specs/`, `catalog/`, `api/contracts/`
- Architecture & boundary checks: `apple/Packages/ArkDeckKit/Tests/ArkDeckContractTests/ArchitectureBoundaryContractTests.swift`
- Targeted Swift tests: `sh apple/Packages/ArkDeckKit/Scripts/run-swiftpm.sh test --filter <Class>`
- macOS App build: `sh hack/ci/run-xcodebuild.sh`
- SDD & hygiene lint: `sh hack/check-sdd.sh` and `python3 hack/check_repo_hygiene.py`
