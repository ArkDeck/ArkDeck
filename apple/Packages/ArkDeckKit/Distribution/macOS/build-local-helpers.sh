#!/bin/bash
set -euo pipefail

# Builds a provisioned pure-Swift helper pair for this Mac only. Release
# distribution remains exclusively owned by build-helpers.sh, which requires
# timestamping, notarization, stapling and Gatekeeper assessment (CHG-2026-089).
distribution_root="$(cd "$(dirname "$0")" && pwd)"
package_root="$(cd "$distribution_root/../.." && pwd)"
output_root="${ARKDECK_LOCAL_HELPER_OUTPUT:-$package_root/.build/arkdeck-macos-local-helpers}"
identity="${ARKDECK_CODESIGN_IDENTITY:-Developer ID Application: Hanfeng Fu (8AQTYW5FKR)}"
cli_profile="${ARKDECK_CLI_PROVISIONING_PROFILE:-}"
daemon_profile="${ARKDECK_DAEMON_PROVISIONING_PROFILE:-}"
team_identifier="8AQTYW5FKR"
keychain_group="$team_identifier.com.arkdeck.shared"
if [[ -z "$cli_profile" || -z "$daemon_profile" ]]; then
  echo "ARKDECK_CLI_PROVISIONING_PROFILE and ARKDECK_DAEMON_PROVISIONING_PROFILE are required" >&2
  exit 64
fi
for profile in "$cli_profile" "$daemon_profile"; do
  if [[ "$profile" != /* || ! -f "$profile" || -L "$profile" ]]; then
    echo "helper provisioning profiles must be physical regular files at absolute paths" >&2
    exit 66
  fi
done
if [[ "$output_root" != /* ]]; then
  echo "ARKDECK_LOCAL_HELPER_OUTPUT must be an absolute path" >&2
  exit 64
fi
if [[ -e "$output_root" || -L "$output_root" ]]; then
  echo "output already exists: $output_root" >&2
  exit 73
fi
if [[ -z "$identity" ]]; then
  echo "ARKDECK_CODESIGN_IDENTITY must not be empty" >&2
  exit 64
fi
if ! security find-identity -v -p codesigning | grep -Fq "$identity"; then
  echo "the requested Developer ID signing identity is unavailable" >&2
  exit 78
fi

profile_root="$(mktemp -d "${TMPDIR:-/tmp}/arkdeck-local-helper-profiles.XXXXXX")"
staging_root=""
cleanup() {
  rm -rf "$profile_root"
  if [[ -n "$staging_root" && -d "$staging_root" ]]; then
    rm -rf "$staging_root"
  fi
}
trap cleanup EXIT

validate_profile() {
  label="$1"
  path="$2"
  expected_application_identifier="$3"
  decoded="$profile_root/$label.plist"
  security cms -D -i "$path" > "$decoded"
  actual_team="$(/usr/libexec/PlistBuddy -c \
    "Print :Entitlements:com.apple.developer.team-identifier" "$decoded")"
  if actual_application_identifier="$(/usr/libexec/PlistBuddy -c \
    "Print :Entitlements:com.apple.application-identifier" "$decoded" 2>/dev/null)"; then
    :
  else
    actual_application_identifier="$(/usr/libexec/PlistBuddy -c \
      "Print :Entitlements:application-identifier" "$decoded")"
  fi
  if [[ "$actual_team" != "$team_identifier" \
    || "$actual_application_identifier" != "$expected_application_identifier" ]]; then
    echo "$label provisioning profile does not authorize its exact ArkDeck application identity" >&2
    exit 78
  fi
  access_groups="$(/usr/libexec/PlistBuddy -c \
    "Print :Entitlements:keychain-access-groups" "$decoded")"
  if ! grep -Fq "$keychain_group" <<< "$access_groups" \
    && ! grep -Fq "$team_identifier.*" <<< "$access_groups"; then
    echo "$label provisioning profile does not authorize the ArkDeck shared Keychain group" >&2
    exit 78
  fi
}

validate_profile "cli" "$cli_profile" "$team_identifier.com.arkdeck.cli"
validate_profile "daemon" "$daemon_profile" "$team_identifier.com.arkdeck.agentd"

# The provisioned local pair uses the release layout with debug binaries
# and no timestamp.
swift build --package-path "$package_root" --arch arm64 -c debug --product arkdeck
swift build --package-path "$package_root" --arch arm64 -c debug --product arkdeck-agentd
bin_root="$(swift build --package-path "$package_root" --arch arm64 -c debug --show-bin-path)"
staging_root="$(mktemp -d "${TMPDIR:-/tmp}/arkdeck-local-helper-build.XXXXXX")"
bash "$distribution_root/package-swift-helpers.sh" \
  "$bin_root" "$staging_root" \
  "$cli_profile" "$daemon_profile" "$identity" --timestamp=none
printf '%s\n' \
  "LOCAL DEVELOPMENT BUILD — not notarized, not stapled, and not for distribution." \
  > "$staging_root/LOCAL-DEVELOPMENT-BUILD.txt"
mkdir -p "$(dirname "$output_root")"
mv "$staging_root" "$output_root"
staging_root=""
rm -rf "$profile_root"
trap - EXIT
echo "local development helper; do not distribute" >&2
echo "$output_root/ArkDeckCLI.app"
