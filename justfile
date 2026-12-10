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

# Run generated contract checks, SDD guard, and repo hygiene lint.
lint:
    python3 apple/Packages/ArkDeckKit/Scripts/generate-clientkit-models.py --check
    python3 hack/release/release_version.py check
    sh hack/check-sdd.sh
    python3 hack/check_repo_hygiene.py

# Run the path-aware local CI plan. Missing base facts select every lane.
ci:
    python3 hack/ci/plan.py \
        --repo-root . \
        --base-revision origin/main \
        --head-revision HEAD \
        --merge-base \
        --include-worktree \
        --run-local

# Read-only SDD and catalog consistency check used by the guard job.
sdd:
    sh hack/check-sdd.sh

# Print the pinned ArkForge commit from apple/Packages/ArkDeckKit/Package.swift.
pin:
    python3 -c 'import sys; sys.path.insert(0, "hack/release"); import build_macos_release; print(build_macos_release.arkforge_pin())'
