#!/bin/sh
# Build ArkDeck through one stable, cache-owned source path.
#
# Xcode and Swift key incremental state by absolute source paths and file
# identity. A cache per physical worktree makes every new Codex worktree pay a
# cold build. This runner checksum-syncs Git-visible files into one stable
# mirror, then serializes the mirror update and build that share its caches.

set -eu

lock_held=0
if [ "${1:-}" = '--arkdeck-internal-lock-held' ]; then
  lock_held=1
  shift
fi

usage() {
  cat <<'EOF'
usage: sh hack/ci/run-xcodebuild.sh [--release]

Default: unsigned Debug build-for-testing (does not execute tests).
--release: signed Release app build using the project's signing settings.

Default cache root:
  ~/Library/Caches/com.arkdeck.ArkDeck/Xcode/Shared

Environment overrides:
  ARKDECK_XCODE_CACHE_ROOT       Absolute cache root owned by this runner.
  ARKDECK_XCODEBUILD_EXECUTABLE  Absolute xcodebuild executable path.
  ARKDECK_XCODE_JOBS            Optional build task limit (1–64).

The runner owns the project, scheme, arm64 architecture, destination,
DerivedData, package caches, module cache, and build action. Both configurations
reuse the same stable source mirror; Xcode separates their build products.
The source mirror contains tracked
and non-ignored untracked files; ignored files stay local.
EOF
}

fail() {
  printf 'run-xcodebuild: ERROR: %s\n' "$1" >&2
  exit "${2:-1}"
}

configuration=Debug
case ${1:-} in
  -h|--help)
    usage
    exit 0
    ;;
  --release)
    configuration=Release
    shift
    ;;
  '') ;;
  *)
    fail "unexpected argument '$1'" 64
    ;;
esac
[ "$#" -eq 0 ] || fail "unexpected argument '$1'" 64

build_jobs=${ARKDECK_XCODE_JOBS:-}
if [ -n "$build_jobs" ]; then
  case $build_jobs in
    *[!0-9]*|0|0*) fail 'ARKDECK_XCODE_JOBS must be an integer from 1 to 64' 64 ;;
  esac
  [ "${#build_jobs}" -le 2 ] && [ "$build_jobs" -le 64 ] ||
    fail 'ARKDECK_XCODE_JOBS must be an integer from 1 to 64' 64
fi

script_dir=$(CDPATH= cd -P -- "$(dirname -- "$0")" && pwd)
script_path=$script_dir/$(basename -- "$0")
repo_root=$(CDPATH= cd -P -- "$script_dir/../.." && pwd)

if [ -n "${ARKDECK_XCODE_CACHE_ROOT:-}" ]; then
  cache_root=$ARKDECK_XCODE_CACHE_ROOT
elif [ -n "${XDG_CACHE_HOME:-}" ]; then
  cache_root=$XDG_CACHE_HOME/com.arkdeck.ArkDeck/Xcode/Shared
elif [ -n "${HOME:-}" ]; then
  cache_root=$HOME/Library/Caches/com.arkdeck.ArkDeck/Xcode/Shared
else
  fail 'HOME and XDG_CACHE_HOME are unset; set ARKDECK_XCODE_CACHE_ROOT' 78
fi

case $cache_root in
  /*) ;;
  *) fail "cache root must be absolute: $cache_root" 64 ;;
esac
case $cache_root/ in
  "$repo_root"/*) fail "cache root must be outside the worktree: $cache_root" 64 ;;
esac

xcodebuild_executable=${ARKDECK_XCODEBUILD_EXECUTABLE:-$(command -v xcodebuild || true)}
[ -n "$xcodebuild_executable" ] || fail 'xcodebuild executable not found' 69
case $xcodebuild_executable in
  /*) ;;
  *) fail "xcodebuild executable must be absolute: $xcodebuild_executable" 64 ;;
esac
[ -x "$xcodebuild_executable" ] || fail "xcodebuild executable is not executable: $xcodebuild_executable" 69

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
derived_data=$cache_root/DerivedData
source_packages=$cache_root/SourcePackages
package_cache=$cache_root/PackageCache
module_cache=$cache_root/ModuleCache
lock_path=$cache_root/build.lock
ignored_paths=$cache_root/ignored-paths
mkdir -p "$derived_data" "$source_packages" "$package_cache" "$module_cache"
# No editor opens this DerivedData and nothing reads its index store, so the
# build passes COMPILER_INDEX_STORE_ENABLE=NO below; the store earlier builds
# wrote is removed so a restored cache stops carrying it.
rm -rf "$derived_data/Index.noindex"

if [ "$lock_held" -eq 0 ]; then
  if [ "$configuration" = Release ]; then
    set -- --release
  fi
  exec /usr/bin/lockf -k "$lock_path" \
    /bin/sh "$script_path" --arkdeck-internal-lock-held "$@"
fi

if [ -L "$workspace_path" ]; then
  rm "$workspace_path"
elif [ -e "$workspace_path" ] && [ ! -d "$workspace_path" ]; then
  fail "cache workspace exists and is not a directory: $workspace_path" 73
fi
mkdir -p "$workspace_path"

# --checksum + --no-times preserves the stable mirror's inode and mtime when a
# different physical worktree has identical bytes. Only real content changes
# invalidate Xcode's incremental graph. Git-ignored products are excluded and
# deleted from the mirror so local build state cannot leak into the build.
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

printf 'ArkDeck Xcode cache: %s\n' "$cache_root" >&2
printf 'ArkDeck Xcode worktree: %s\n' "$repo_root" >&2

# Package targets have their own projects: the App's ARCHS does not constrain
# their Release defaults. Pass arm64 at invocation scope so dependencies cannot
# silently build an unused Intel slice. Do not override Release signing here:
# the App and SwiftPM resource bundles intentionally have different settings.
if [ "$configuration" = Release ]; then
  set -- -onlyUsePackageVersionsFromResolvedFile build
else
  set -- -onlyUsePackageVersionsFromResolvedFile \
    CODE_SIGNING_ALLOWED=NO \
    SWIFT_OPTIMIZATION_LEVEL=-Onone \
    SWIFT_COMPILATION_MODE=singlefile \
    build-for-testing
  if [ -f "$source_packages/workspace-state.json" ] && command -v python3 >/dev/null 2>&1; then
    if python3 - "$source_packages" \
      "$workspace_path/apple/Packages/ArkDeckKit/Package.resolved" \
      "$workspace_path/apple/ArkDeck.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved" <<'PY'
import json, os, sys

source_packages, *resolved_paths = sys.argv[1:]
ws_path = os.path.join(source_packages, "workspace-state.json")
try:
    ws = json.load(open(ws_path, encoding="utf-8"))
except Exception:
    sys.exit(1)

checked_out = {}
for dep in ws.get("object", {}).get("dependencies", []):
    state = dep.get("state") or {}
    if state.get("name") != "sourceControlCheckout":
        continue
    identity = (dep.get("packageRef") or {}).get("identity")
    rev = (state.get("checkoutState") or {}).get("revision")
    subpath = dep.get("subpath")
    if identity and rev and subpath:
        checked_out[identity.lower()] = (rev, subpath)

found_any_resolved = False
for path in resolved_paths:
    if not os.path.isfile(path):
        continue
    found_any_resolved = True
    try:
        data = json.load(open(path, encoding="utf-8"))
    except Exception:
        sys.exit(1)
    for pin in data.get("pins", []):
        if pin.get("kind") != "remoteSourceControl":
            continue
        identity = (pin.get("identity") or "").lower()
        rev = (pin.get("state") or {}).get("revision")
        entry = checked_out.get(identity)
        if not entry or entry[0] != rev:
            sys.exit(1)
        if not os.path.isdir(os.path.join(source_packages, "checkouts", entry[1])):
            sys.exit(1)

sys.exit(0 if found_any_resolved else 1)
PY
    then
      set -- -skipPackageUpdates "$@"
    fi
  fi
fi
if [ -n "$build_jobs" ]; then
  set -- -jobs "$build_jobs" "$@"
fi

exec env \
  CLANG_MODULE_CACHE_PATH="$module_cache" \
  SWIFTPM_MODULECACHE_OVERRIDE="$module_cache" \
  "$xcodebuild_executable" \
  -project "$workspace_path/apple/ArkDeck.xcodeproj" \
  -scheme ArkDeck \
  -configuration "$configuration" \
  -destination platform=macOS,arch=arm64 \
  -derivedDataPath "$derived_data" \
  -clonedSourcePackagesDirPath "$source_packages" \
  -packageCachePath "$package_cache" \
  -showBuildTimingSummary \
  -hideShellScriptEnvironment \
  ARCHS=arm64 \
  ONLY_ACTIVE_ARCH=YES \
  COMPILATION_CACHE_ENABLE_CACHING=YES \
  COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS=YES \
  COMPILER_INDEX_STORE_ENABLE=NO \
  "$@"
