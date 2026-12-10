#!/bin/sh
# Run ArkDeckKit SwiftPM commands through one stable, user-level build path.
#
# SwiftPM keys parts of its build graph by source path and file identity.
# Pointing multiple physical worktrees at one scratch directory can therefore
# leave the graph watching the wrong checkout. This runner checksum-syncs Git-
# visible source into a stable cache-owned mirror, then serializes the mirror
# update plus the whole build/test invocation.

set -eu

lock_held=0
if [ "${1:-}" = '--arkdeck-internal-lock-held' ]; then
  lock_held=1
  shift
fi

usage() {
  cat <<'EOF'
usage: sh apple/Packages/ArkDeckKit/Scripts/run-swiftpm.sh {build|test} [swiftpm options]

Default cache root:
  ~/Library/Caches/com.arkdeck.ArkDeck/SwiftPM/ArkDeckKit

Environment overrides:
  ARKDECK_SWIFTPM_CACHE_ROOT  Absolute cache root owned by this runner.
  ARKDECK_SWIFT_EXECUTABLE    Absolute Swift executable path.

The runner builds only arm64 and owns --arch and --triple; callers cannot
override the architecture. It also owns --package-path, --scratch-path, and
--cache-path so every worktree sees the same logical source and build paths.
The source mirror contains tracked and non-ignored untracked files; ignored
files stay local.
The cache root is the only build state this runner creates, and it persists
on purpose: every worktree on the machine shares it, and deleting it costs a
cold build of the whole package. Point ARKDECK_SWIFTPM_CACHE_ROOT elsewhere
only for isolation you will delete afterwards; a root left in a scratch
directory nobody cleans is a stranded copy of the whole build. Running swift
build or swift test --package-path directly in a worktree bypasses this
runner and leaves a private .build of one to two gigabytes in that worktree.
Every target treats Swift's DeprecatedDeclaration diagnostic group as an
error so local and CI test runs enforce the current SDK surface.
EOF
}

fail() {
  printf 'run-swiftpm: ERROR: %s\n' "$1" >&2
  exit "${2:-1}"
}

case ${1:-} in
  -h|--help)
    usage
    exit 0
    ;;
  build|test)
    swift_command=$1
    shift
    ;;
  '')
    usage >&2
    exit 64
    ;;
  *)
    fail "unsupported command '$1' (expected build or test)" 64
    ;;
esac

for argument in "$@"; do
  case $argument in
    --package-path|--package-path=*|--scratch-path|--scratch-path=*|--cache-path|--cache-path=*|--arch|--arch=*|--triple|--triple=*)
      fail "'$argument' is managed by this runner" 64
      ;;
  esac
done

script_dir=$(CDPATH= cd -P -- "$(dirname -- "$0")" && pwd)
script_path=$script_dir/$(basename -- "$0")
repo_root=$(CDPATH= cd -P -- "$script_dir/../../../.." && pwd)

if [ -n "${ARKDECK_SWIFTPM_CACHE_ROOT:-}" ]; then
  cache_root=$ARKDECK_SWIFTPM_CACHE_ROOT
elif [ -n "${XDG_CACHE_HOME:-}" ]; then
  cache_root=$XDG_CACHE_HOME/com.arkdeck.ArkDeck/SwiftPM/ArkDeckKit
elif [ -n "${HOME:-}" ]; then
  cache_root=$HOME/Library/Caches/com.arkdeck.ArkDeck/SwiftPM/ArkDeckKit
else
  fail 'HOME and XDG_CACHE_HOME are unset; set ARKDECK_SWIFTPM_CACHE_ROOT' 78
fi

case $cache_root in
  /*) ;;
  *) fail "cache root must be absolute: $cache_root" 64 ;;
esac
case $cache_root/ in
  "$repo_root"/*) fail "cache root must be outside the worktree: $cache_root" 64 ;;
esac

swift_executable=${ARKDECK_SWIFT_EXECUTABLE:-$(command -v swift || true)}
[ -n "$swift_executable" ] || fail 'swift executable not found' 69
case $swift_executable in
  /*) ;;
  *) fail "Swift executable must be absolute: $swift_executable" 64 ;;
esac
[ -x "$swift_executable" ] || fail "Swift executable is not executable: $swift_executable" 69

# Keeps the cache root private: it holds build products for every worktree on
# this machine and is created here rather than by the caller.
#
# It also reaches the test processes, and there it hides one class of fixture
# defect. A test that creates a directory or file without an explicit mode
# inherits this 077 and lands private by accident, so a production check that
# requires privacy passes both here and in CI, which runs the suite through
# this runner. The same fixture under a developer's default 022 lands 0755 or
# 0644 and the check fails. Two AgentDaemonContractTests daemon tests shipped
# that way: they built the daemon state directory with an implicit
# withIntermediateDirectories create, and the daemon - which requires
# `st_mode & 0o077 == 0` of its state root - refused to bind its socket, which
# reached the test only as `connect failed: errno 2`.
#
# So this line is not a verification boundary. Reproduce that class with a
# direct `swift test` under the ambient umask, and fix it by giving the fixture
# an explicit mode, never by relaxing the production requirement.
umask 077
cache_root_created=0
if [ ! -d "$cache_root" ]; then
  mkdir -p "$cache_root"
  cache_root_created=1
fi
cache_root=$(CDPATH= cd -P -- "$cache_root" && pwd)

case $cache_root/ in
  "$repo_root"/*)
    if [ "$cache_root_created" -eq 1 ]; then
      rmdir "$cache_root" 2>/dev/null || true
    fi
    fail "cache root must be outside the worktree: $cache_root" 64
    ;;
esac

workspace_path=$cache_root/workspace
scratch_path=$cache_root/build
dependency_cache=$cache_root/dependencies
module_cache=$cache_root/ModuleCache
lock_path=$cache_root/build.lock
ignored_paths=$cache_root/ignored-paths
mkdir -p "$scratch_path" "$dependency_cache" "$module_cache"

if [ "$lock_held" -eq 0 ]; then
  exec /usr/bin/lockf -k "$lock_path" \
    /bin/sh "$script_path" --arkdeck-internal-lock-held "$swift_command" "$@"
fi

if [ -L "$workspace_path" ]; then
  # Migrate the original symlink-based cache layout. A real mirror is required
  # because llbuild also notices inode changes across physical worktrees.
  rm "$workspace_path"
elif [ -e "$workspace_path" ] && [ ! -d "$workspace_path" ]; then
  fail "cache workspace exists and is not a directory: $workspace_path" 73
fi
mkdir -p "$workspace_path"

# Keep the mirror small and private: Git-ignored build products and local-only
# files are neither copied nor retained. --checksum + --no-times means a fresh
# worktree with identical bytes leaves the mirror's inode and mtime untouched,
# while real edits, additions, and deletions update the mirror before SwiftPM.
# Git prints repo-relative paths; the leading slash anchors each rsync pattern
# to the transfer root. Without it a single-segment ignored name (say a
# root-only `/cache-dir/` in .gitignore) matches at every depth, excluding and
# then deleting an identically named tracked directory inside the mirror.
mirrored_index=$cache_root/mirrored-git-index.json
rm -f "$mirrored_index.pending"
fast_sync_ok=0
if command -v python3 >/dev/null 2>&1; then
  if python3 - "$repo_root" "$workspace_path" "$mirrored_index" <<'PY'
import json, os, shutil, subprocess, sys, tempfile

repo_root, workspace_path, manifest_path = sys.argv[1], sys.argv[2], sys.argv[3]

def clear_manifest():
    try:
        os.unlink(manifest_path)
    except FileNotFoundError:
        pass

def git(*args):
    res = subprocess.run(
        ["git", "-C", repo_root, *args],
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        check=False,
    )
    return res.stdout if res.returncode == 0 else None

if git("rev-parse", "--verify", "-q", "HEAD") is None:
    clear_manifest()
    sys.exit(1)
status = git("status", "--porcelain", "--untracked-files=normal", "-z")
if status is None or len(status) != 0:
    clear_manifest()
    sys.exit(1)
ls_out = git("ls-files", "-s", "-z")
if ls_out is None:
    clear_manifest()
    sys.exit(1)

current = {}
for raw in ls_out.split(b"\x00"):
    if not raw:
        continue
    header, sep, path_bytes = raw.partition(b"\t")
    if not sep:
        clear_manifest()
        sys.exit(1)
    try:
        mode, sha, stage = header.decode("ascii").split(" ")
        rel = path_bytes.decode("utf-8")
    except ( UnicodeDecodeError, ValueError ):
        clear_manifest()
        sys.exit(1)
    if stage != "0":
        clear_manifest()
        sys.exit(1)
    try:
        st = os.lstat(os.path.join(repo_root, rel))
    except OSError:
        clear_manifest()
        sys.exit(1)
    current[rel] = [mode, sha, st.st_size]

def save_manifest(target_path):
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(target_path), prefix=".mirror-idx-")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(current, fh, separators=(",", ":"))
        os.replace(tmp, target_path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise

if not os.path.isfile(manifest_path):
    save_manifest(manifest_path + ".pending")
    sys.exit(2)

try:
    with open(manifest_path, "r", encoding="utf-8") as fh:
        previous = json.load(fh)
    if not isinstance(previous, dict):
        raise ValueError("invalid manifest")
except Exception:
    clear_manifest()
    sys.exit(1)

ws_abs = os.path.abspath(workspace_path)

def remove_path(target):
    if os.path.islink(target) or os.path.isfile(target):
        os.unlink(target)
    elif os.path.isdir(target):
        shutil.rmtree(target)

for removed in set(previous) - set(current):
    dst = os.path.join(ws_abs, removed)
    if os.path.lexists(dst):
        remove_path(dst)
        parent = os.path.dirname(dst)
        while parent.startswith(ws_abs + os.sep) and parent != ws_abs:
            try:
                os.rmdir(parent)
            except OSError:
                break
            parent = os.path.dirname(parent)

for rel, meta in current.items():
    dst = os.path.join(ws_abs, rel)
    if previous.get(rel) == meta and os.path.lexists(dst):
        continue
    src = os.path.join(repo_root, rel)
    parts = rel.split("/")[:-1]
    cur_dir = ws_abs
    for part in parts:
        cur_dir = os.path.join(cur_dir, part)
        if os.path.islink(cur_dir) or os.path.isfile(cur_dir):
            os.unlink(cur_dir)
        if not os.path.isdir(cur_dir):
            os.mkdir(cur_dir, 0o700)
    if os.path.islink(src):
        target = os.readlink(src)
        if os.path.lexists(dst):
            remove_path(dst)
        os.symlink(target, dst)
    else:
        if os.path.isdir(dst) and not os.path.islink(dst):
            shutil.rmtree(dst)
        src_mode = os.lstat(src).st_mode & 0o777
        fd, tmp_dst = tempfile.mkstemp(dir=os.path.dirname(dst), prefix=".sync-")
        try:
            with open(src, "rb") as rfh, os.fdopen(fd, "wb") as wfh:
                shutil.copyfileobj(rfh, wfh, length=1024 * 1024)
            os.chmod(tmp_dst, src_mode)
            os.replace(tmp_dst, dst)
        except BaseException:
            try:
                os.unlink(tmp_dst)
            except OSError:
                pass
            raise

save_manifest(manifest_path)
PY
  then
    fast_sync_ok=1
  else
    rc=$?
    if [ "$rc" -ne 2 ]; then
      rm -f "$mirrored_index.pending"
    fi
  fi
fi

if [ "$fast_sync_ok" -eq 0 ]; then
  git -C "$repo_root" ls-files --others --ignored --exclude-standard --directory -z \
    > "$ignored_paths"
  if [ -s "$ignored_paths" ]; then
    /usr/bin/xargs -0 /usr/bin/printf '/%s\0' < "$ignored_paths" \
      > "$ignored_paths.anchored"
    mv -f "$ignored_paths.anchored" "$ignored_paths"
  fi
  /usr/bin/rsync -ac --no-times --delete --delete-excluded --from0 \
    --exclude=.git --exclude-from="$ignored_paths" \
    "$repo_root/" "$workspace_path/"
  if [ -f "$mirrored_index.pending" ]; then
    mv -f "$mirrored_index.pending" "$mirrored_index"
  fi
fi

stable_package=$workspace_path/apple/Packages/ArkDeckKit
# Some contract fixtures deliberately resolve executables through
# #filePath -> PackageRoot/.build/debug. Keep that compatibility path while
# the real scratch directory remains outside every source worktree.
ln -sfn "$scratch_path" "$stable_package/.build"

# APIBaselineGateContractTests now typechecks directly against the built package
# modules instead of spawning a second SwiftPM scratch build. Purge any legacy
# api-baseline-build scratch so restored caches stop carrying ~1 GB of duplicate
# checkouts, object files, and index data.
rm -rf "$cache_root/api-baseline-build" "$cache_root/arkdeck-manual-ui-test-modules" "$stable_package/APIBaseline/.build"

# lockf owns the lock while this inner runner and SwiftPM execute. Keeping the
# lock descriptor out of the test process prevents a detached child from
# accidentally retaining the cache lock after SwiftPM exits.
printf 'ArkDeck SwiftPM cache: %s\n' "$cache_root" >&2
printf 'ArkDeck SwiftPM worktree: %s\n' "$repo_root" >&2

# Nothing reads the index store this runner used to write: no editor opens the
# mirror, and no script consumes index data. Indexing while building costs
# compile time on every changed file and, at 261 MB of a 2.0 GB debug scratch,
# about an eighth of the CI cache upload and download. The stale store from
# earlier builds is removed so a restored cache stops carrying it; the build
# never reads it back, and the runner owns only its arm64 build directory.
for stale_index in "$scratch_path"/arm64-apple-macosx/*/index "$scratch_path"/out/Index.noindex; do
  if [ -d "$stale_index" ]; then
    rm -rf "$stale_index"
  fi
done

exec env \
  CLANG_MODULE_CACHE_PATH="$module_cache" \
  SWIFTPM_MODULECACHE_OVERRIDE="$module_cache" \
  "$swift_executable" "$swift_command" \
  --arch arm64 \
  --package-path "$stable_package" \
  --scratch-path "$scratch_path" \
  --cache-path "$dependency_cache" \
  -Xswiftc -Werror \
  -Xswiftc DeprecatedDeclaration \
  --disable-index-store \
  "$@"
