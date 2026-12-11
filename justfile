# ArkDeck task runner.
#
# Recipes wrap the scripts the repository already uses. They do not fetch
# dependencies, select a toolchain, or replace hack/ci/plan.py.

set shell := ["bash", "-eu", "-o", "pipefail", "-c"]

# List the recipes.
default:
    @just --list

# Build the Swift package (App libraries, Swift Runtime, arkdeck-agentd, and arkdeck CLI).
build-swift:
    sh apple/Packages/ArkDeckKit/Scripts/run-swiftpm.sh build

# Build the macOS app with the shared Xcode runner. Extra arguments are forwarded.
build-app *args:
    sh hack/ci/run-xcodebuild.sh {{args}}

# Build the Swift package.
build: build-swift

# Test the Swift package. Pass a class name to filter.
test-swift filter="":
    #!/usr/bin/env bash
    set -euo pipefail
    if [[ -n "{{filter}}" ]]; then
        sh apple/Packages/ArkDeckKit/Scripts/run-swiftpm.sh test --filter "{{filter}}"
    else
        sh apple/Packages/ArkDeckKit/Scripts/run-swiftpm.sh test --parallel
    fi

# Run the default Swift test entry point.
test: test-swift

# Run repository contract, generator zero-drift, version lockstep, and source-hygiene lints.
lint:
    sh hack/check-repo.sh

# Run the path-aware local CI plan. Missing base facts select every lane.
ci:
    python3 hack/ci/plan.py \
        --repo-root . \
        --base-revision origin/main \
        --head-revision HEAD \
        --merge-base \
        --include-worktree \
        --run-local

# Print the pinned ArkForge commit from apple/Packages/ArkDeckKit/Package.swift.
pin:
    python3 -c 'import sys; sys.path.insert(0, "hack/release"); import build_macos_release; print(build_macos_release.arkforge_pin())'
