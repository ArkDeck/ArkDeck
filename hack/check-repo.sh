#!/bin/sh
# Read-only repository contract, hygiene, and zero-drift lint entry point.
# Interpreter resolution order:
#   1. ARKDECK_PYTHON explicit override
#   2. current checkout .venv-repo (or legacy .venv-sdd)
#   3. primary checkout shared .venv-repo (or legacy .venv-sdd) via git common-dir
#   4. python3 on PATH
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REPO_DIR=$(dirname -- "$SCRIPT_DIR")
PIN_FILE="$REPO_DIR/hack/requirements-repo.txt"

fail() {
  printf 'check-repo: preflight failed\n' >&2
  printf 'check-repo: interpreter (%s): %s\n' "$1" "$2" >&2
  printf 'check-repo: reason: %s\n' "$3" >&2
  printf 'check-repo: bootstrap: run hack/bootstrap-repo.sh once on this machine, or set ARKDECK_PYTHON to a Python that satisfies hack/requirements-repo.txt\n' >&2
  exit 2
}

PYTHON=
SOURCE=
if [ -n "${ARKDECK_PYTHON:-}" ]; then
  PYTHON=$ARKDECK_PYTHON
  SOURCE=explicit
elif [ -x "$REPO_DIR/.venv-repo/bin/python" ]; then
  PYTHON="$REPO_DIR/.venv-repo/bin/python"
  SOURCE=worktree
elif [ -x "$REPO_DIR/.venv-sdd/bin/python" ]; then
  PYTHON="$REPO_DIR/.venv-sdd/bin/python"
  SOURCE=worktree-legacy
else
  shared_python=
  if common_dir=$(git -C "$REPO_DIR" rev-parse --git-common-dir 2>/dev/null) \
      && [ -n "$common_dir" ]; then
    case $common_dir in
      /*) : ;;
      *) common_dir="$REPO_DIR/$common_dir" ;;
    esac
    if common_dir=$(CDPATH= cd -- "$common_dir" 2>/dev/null && pwd -P); then
      primary_dir=$(dirname -- "$common_dir")
      if [ -x "$primary_dir/.venv-repo/bin/python" ]; then
        shared_python="$primary_dir/.venv-repo/bin/python"
      elif [ -x "$primary_dir/.venv-sdd/bin/python" ]; then
        shared_python="$primary_dir/.venv-sdd/bin/python"
      fi
    fi
  fi
  if [ -n "$shared_python" ]; then
    PYTHON=$shared_python
    SOURCE=shared
  else
    PYTHON=python3
    SOURCE=PATH
  fi
fi

case $PYTHON in
  */*)
    if [ ! -f "$PYTHON" ] || [ ! -x "$PYTHON" ]; then
      fail "$SOURCE" "$PYTHON" "no executable interpreter at this path"
    fi
    ;;
  *)
    if ! command -v "$PYTHON" >/dev/null 2>&1; then
      fail "$SOURCE" "$PYTHON" "no executable interpreter with this name on PATH"
    fi
    ;;
esac

if [ ! -f "$PIN_FILE" ]; then
  fail "$SOURCE" "$PYTHON" "dependency pin file is missing: hack/requirements-repo.txt"
fi
cr=$(printf '\r')
tab=$(printf '\t')
pin_lines=$(sed -e "s/$cr\$//" -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "$PIN_FILE" | grep -v '^#' | grep '^PyYAML' || true)
if [ -z "$pin_lines" ]; then
  pin_count=0
else
  pin_count=$(printf '%s\n' "$pin_lines" | wc -l | tr -d ' ')
fi
case $pin_count in
  0) fail "$SOURCE" "$PYTHON" "no PyYAML pin found in hack/requirements-repo.txt" ;;
  1) : ;;
  *) fail "$SOURCE" "$PYTHON" "duplicated PyYAML entries in hack/requirements-repo.txt" ;;
esac
case $pin_lines in
  *' '*|*"$tab"*)
    fail "$SOURCE" "$PYTHON" "malformed PyYAML entry in hack/requirements-repo.txt (need exact PyYAML==<version>)"
    ;;
  PyYAML==?*)
    PIN_VERSION=${pin_lines#PyYAML==}
    ;;
  *)
    fail "$SOURCE" "$PYTHON" "malformed PyYAML entry in hack/requirements-repo.txt (need exact PyYAML==<version>)"
    ;;
esac

probe='try:
    import yaml
except Exception:
    print("REPO-YAML-MISSING")
else:
    print("REPO-YAML " + str(getattr(yaml, "__version__", "unknown")))'
if ! probe_out=$("$PYTHON" -c "$probe" 2>/dev/null); then
  fail "$SOURCE" "$PYTHON" "selected interpreter failed to start"
fi
case $probe_out in
  "REPO-YAML $PIN_VERSION") : ;;
  "REPO-YAML-MISSING")
    fail "$SOURCE" "$PYTHON" "PyYAML is not importable by the selected interpreter"
    ;;
  "REPO-YAML "*)
    fail "$SOURCE" "$PYTHON" "PyYAML version drift: found ${probe_out#REPO-YAML }, pinned $PIN_VERSION"
    ;;
  *)
    fail "$SOURCE" "$PYTHON" "selected interpreter did not complete the dependency preflight"
    ;;
esac

exec "$PYTHON" "$SCRIPT_DIR/check_repo.py" "$@"
