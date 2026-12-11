#!/bin/sh
# One-time local bootstrap for the repository lint/contract Python venv.
# Creates or updates `.venv-repo` in the primary Git checkout and installs
# `hack/requirements-repo.txt` with exact version verification.
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REPO_DIR=$(dirname -- "$SCRIPT_DIR")
REQ_FILE="$REPO_DIR/hack/requirements-repo.txt"

bfail() {
  printf 'bootstrap-repo: %s\n' "$1" >&2
  exit 2
}

[ -f "$REQ_FILE" ] || bfail "dependency pin file is missing: hack/requirements-repo.txt"

cr=$(printf '\r')
tab=$(printf '\t')
pin_lines=$(sed -e "s/$cr\$//" -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "$REQ_FILE" | grep -v '^#' | grep '^PyYAML' || true)
if [ -z "$pin_lines" ]; then
  pin_count=0
else
  pin_count=$(printf '%s\n' "$pin_lines" | wc -l | tr -d ' ')
fi
[ "$pin_count" = 1 ] || bfail "hack/requirements-repo.txt must contain exactly one PyYAML pin (found $pin_count)"
case $pin_lines in
  *' '*|*"$tab"*) bfail "malformed PyYAML entry in hack/requirements-repo.txt (need exact PyYAML==<version>)" ;;
  PyYAML==?*) PIN_VERSION=${pin_lines#PyYAML==} ;;
  *) bfail "malformed PyYAML entry in hack/requirements-repo.txt (need exact PyYAML==<version>)" ;;
esac

common_dir=$(git -C "$REPO_DIR" rev-parse --git-common-dir 2>/dev/null) \
  || bfail "requires a Git working tree (git rev-parse --git-common-dir failed)"
[ -n "$common_dir" ] || bfail "requires a Git working tree (empty git common directory)"
case $common_dir in
  /*) : ;;
  *) common_dir="$REPO_DIR/$common_dir" ;;
esac
common_dir=$(CDPATH= cd -- "$common_dir" 2>/dev/null && pwd -P) \
  || bfail "cannot canonicalize the git common directory"
PRIMARY_DIR=$(dirname -- "$common_dir")
VENV_DIR="$PRIMARY_DIR/.venv-repo"
VENV_PY="$VENV_DIR/bin/python"

BASE_PYTHON=${ARKDECK_BOOTSTRAP_PYTHON:-python3}

LOCK_DIR="$VENV_DIR.bootstrap-lock"
if ! mkdir "$LOCK_DIR" 2>/dev/null; then
  bfail "another bootstrap appears to be running (lock exists: $LOCK_DIR)"
fi
trap 'rmdir "$LOCK_DIR" 2>/dev/null || true' EXIT

if [ ! -e "$VENV_DIR" ]; then
  "$BASE_PYTHON" -m venv "$VENV_DIR" \
    || bfail "venv creation failed at $VENV_DIR (base interpreter: $BASE_PYTHON)"
fi
[ -f "$VENV_PY" ] && [ -x "$VENV_PY" ] \
  || bfail "no executable venv python at $VENV_PY"

"$VENV_PY" -m pip install --require-virtualenv -r "$REQ_FILE" \
  || bfail "pip install failed for hack/requirements-repo.txt in $VENV_DIR"

actual=$("$VENV_PY" -c 'import yaml; print(yaml.__version__)' 2>/dev/null) \
  || bfail "post-install verification failed: venv python cannot import yaml"
[ "$actual" = "$PIN_VERSION" ] \
  || bfail "post-install verification failed: PyYAML $actual != pinned $PIN_VERSION"

printf 'bootstrap-repo: OK — %s provides PyYAML==%s\n' "$VENV_PY" "$actual"
