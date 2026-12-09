#!/bin/bash
# Lays out and signs the pure-Swift macOS helper pair (`ArkDeckCLI.app` and its
# nested `ArkDeckAgent.app`, CHG-2026-089). Its callers own building, profile
# validation, and release notarization:
# - build-helpers.sh: Release binaries, Developer ID with secure timestamp,
#   notarization, stapling, and Gatekeeper assessment.
# - build-local-helpers.sh: Debug binaries with provisioned Developer ID
#   identities and `--timestamp=none`, for local development on this Mac only.
#
# Layout:
#   ArkDeckCLI.app/Contents/{Info.plist,embedded.provisionprofile,MacOS/arkdeck,
#     Resources/ArkDeckKit_ArkDeckWorkflows.bundle,
#     Resources/ArkDeckKit_ArkDeckLaunchAgent.bundle}
#   ArkDeckCLI.app/Contents/Helpers/ArkDeckAgent.app/Contents/{Info.plist,
#     embedded.provisionprofile,MacOS/arkdeck-agentd,
#     Resources/ArkDeckKit_ArkDeckWorkflows.bundle,
#     Resources/ArkDeckKit_ArkDeckLaunchAgent.bundle}
#
# Usage: package-swift-helpers.sh <binaries> <staging> <cli-profile>
#          <daemon-profile> <identity> <--timestamp|--timestamp=none>
# Environment: ARKDECK_CODESIGN_KEYCHAIN (optional) names the keychain that
# holds <identity>, such as the release-rc workflow's temporary one; an ad hoc
# signature ignores it.
set -euo pipefail
if [[ "$#" != 6 ]]; then
  echo "usage: package-swift-helpers.sh <binaries> <staging> <cli-profile> <daemon-profile>" \
    "<identity> <--timestamp|--timestamp=none>" >&2
  exit 64
fi
binaries="$1"
staging_root="$2"
cli_profile="$3"
daemon_profile="$4"
identity="$5"
timestamp="$6"
case "$timestamp" in --timestamp | --timestamp=none) ;; *) exit 64 ;; esac
if [[ -z "$identity" || ("$identity" == - && "$timestamp" != --timestamp=none) ]]; then
  echo "an ad hoc signature carries no secure timestamp; a signing identity must be named" >&2
  exit 64
fi

distribution_root="$(cd "$(dirname "$0")" && pwd)"
team_identifier="8AQTYW5FKR"
workflows_resource_bundle="$binaries/ArkDeckKit_ArkDeckWorkflows.bundle"
launch_agent_resource_bundle="$binaries/ArkDeckKit_ArkDeckLaunchAgent.bundle"

if [[ "$identity" == - ]]; then
  anchor=""
else
  anchor="anchor apple generic and certificate leaf[subject.OU] = \"$team_identifier\" and "
fi
keychain_arguments=()
if [[ "$identity" != - && -n "${ARKDECK_CODESIGN_KEYCHAIN:-}" ]]; then
  if [[ "$ARKDECK_CODESIGN_KEYCHAIN" != /* || ! -f "$ARKDECK_CODESIGN_KEYCHAIN" ]]; then
    echo "ARKDECK_CODESIGN_KEYCHAIN must be an absolute path to a keychain file" >&2
    exit 66
  fi
  keychain_arguments=(--keychain "$ARKDECK_CODESIGN_KEYCHAIN")
fi

for executable in arkdeck arkdeck-agentd; do
  if [[ ! -f "$binaries/$executable" || -L "$binaries/$executable" || ! -x "$binaries/$executable" ]]; then
    echo "$binaries/$executable must be an executable regular file" >&2
    exit 66
  fi
  if [[ "$(lipo -archs "$binaries/$executable")" != arm64 ]]; then
    echo "$executable must be a thin arm64 executable" >&2
    exit 65
  fi
done
for resource_bundle in "$workflows_resource_bundle" "$launch_agent_resource_bundle"; do
  if [[ ! -d "$resource_bundle" || -L "$resource_bundle" ]]; then
    echo "required SwiftPM resource bundle is missing: $resource_bundle" >&2
    exit 66
  fi
done
for input in "$cli_profile" "$daemon_profile"; do
  if [[ ! -f "$input" || -L "$input" ]]; then
    echo "$input must be a regular file" >&2
    exit 66
  fi
done
if [[ ! -d "$staging_root" || -L "$staging_root" || -e "$staging_root/ArkDeckCLI.app" ]]; then
  echo "the staging root must be an existing directory that holds no helper yet" >&2
  exit 73
fi

cli_bundle="$staging_root/ArkDeckCLI.app"
daemon_bundle="$cli_bundle/Contents/Helpers/ArkDeckAgent.app"
mkdir -p \
  "$cli_bundle/Contents/MacOS" "$cli_bundle/Contents/Resources" \
  "$daemon_bundle/Contents/MacOS" "$daemon_bundle/Contents/Resources"
cp "$distribution_root/ArkDeckCLI-Info.plist" "$cli_bundle/Contents/Info.plist"
cp "$distribution_root/ArkDeckAgent-Info.plist" "$daemon_bundle/Contents/Info.plist"
cp "$cli_profile" "$cli_bundle/Contents/embedded.provisionprofile"
cp "$daemon_profile" "$daemon_bundle/Contents/embedded.provisionprofile"
cp "$binaries/arkdeck" "$cli_bundle/Contents/MacOS/arkdeck"
cp "$binaries/arkdeck-agentd" "$daemon_bundle/Contents/MacOS/arkdeck-agentd"
cp -R "$workflows_resource_bundle" "$cli_bundle/Contents/Resources/"
cp -R "$launch_agent_resource_bundle" "$cli_bundle/Contents/Resources/"
cp -R "$workflows_resource_bundle" "$daemon_bundle/Contents/Resources/"
cp -R "$launch_agent_resource_bundle" "$daemon_bundle/Contents/Resources/"
chmod 700 "$cli_bundle/Contents/MacOS/arkdeck" "$daemon_bundle/Contents/MacOS/arkdeck-agentd"

# Nested code first. Each bundle's identifier is its Info.plist's
# CFBundleIdentifier, and its entitlements authorize the shared Data Protection
# Keychain access group required by the daemon and CLI helper validator.
codesign --force --sign "$identity" --options runtime "$timestamp" \
  ${keychain_arguments[@]+"${keychain_arguments[@]}"} --entitlements "$distribution_root/ArkDeckAgent.entitlements" "$daemon_bundle"
codesign --force --sign "$identity" --options runtime "$timestamp" \
  ${keychain_arguments[@]+"${keychain_arguments[@]}"} --entitlements "$distribution_root/ArkDeckCLI.entitlements" "$cli_bundle"
codesign --verify --strict --deep --verbose=2 "$cli_bundle"
codesign --verify --strict -R "=${anchor}identifier \"com.arkdeck.agentd\"" "$daemon_bundle"
codesign --verify --strict -R "=${anchor}identifier \"com.arkdeck.cli\"" "$cli_bundle"
