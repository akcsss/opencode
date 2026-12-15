#!/usr/bin/env bash
# publish-cli.sh --check-downgrade | <build-archives dir> <sign-macos dir> <sign-windows dir>:
# With --check-downgrade, checks the read-only live CLI update feed so publish-cli fails before
# build-provenance attestation or npm publish if a newer version is already live (no AWS/R2 credentials needed).
# Otherwise uploads the standalone CLI archives to opencode.ai/files and registers the cli (and, off latest,
# cli-node) update artifacts, re-running the live downgrade check as defense-in-depth.
. "$(dirname "$0")/lib.sh"

live_cli=""
trap 'rm -f "${live_cli:-}"' EXIT

check_live_cli_downgrade() {
  local wire_channel update_base cli_status live_ver
  case "${OPENCODE_CHANNEL:-}" in
    latest) wire_channel=latest ;;
    dev|pr) wire_channel=dev ;;
    *) die "Unsupported OPENCODE_CHANNEL '${OPENCODE_CHANNEL:-}'" ;;
  esac

  update_base="https://opencode.ai/update"
  if dry_run && [[ "${OPENCODE_UPDATE_BASE_URL:-}" =~ ^http://127\.0\.0\.1:[0-9]+$ ]]; then
    update_base="$OPENCODE_UPDATE_BASE_URL"
  elif dry_run; then
    echo "dry-run: skipping live CLI downgrade check"
    return 0
  fi
  live_cli=$(mktemp) || die "Failed to create temporary file"
  cli_status=$(fetch_url "$update_base/api/$wire_channel/cli/opencode" "$live_cli")
  if [ "$cli_status" = 200 ]; then
    live_ver=$(jq -er '.version | select(type == "string" and length > 0)' "$live_cli" | tr -d '\r') ||
      die "Malformed HTTP 200 JSON from live CLI feed $update_base/api/$wire_channel/cli/opencode"
    check_no_downgrade cli "$live_ver" "$OPENCODE_VERSION"
  elif [ "$cli_status" != 404 ]; then
    die "Live CLI feed $update_base/api/$wire_channel/cli/opencode returned HTTP $cli_status"
  fi
}

if [ "${1:-}" = "--check-downgrade" ]; then
  check_live_cli_downgrade
  exit 0
fi

[ "$#" -eq 3 ] || die "Usage: publish-cli.sh --check-downgrade | <build-archives dir> <sign-macos dir> <sign-windows dir>"
archives=$1 macos=$2 windows=$3
check_live_cli_downgrade

cli=()
for target in linux-arm64 linux-x64 linux-x64-baseline linux-arm64-musl linux-x64-musl linux-x64-baseline-musl; do cli+=("$archives/opencode-$target.tar.gz"); done
for target in darwin-arm64 darwin-x64 darwin-x64-baseline; do cli+=("$macos/opencode-$target.zip"); done
for target in windows-arm64 windows-x64 windows-x64-baseline; do cli+=("$windows/opencode-$target.zip"); done

files=$(upload_files "${cli[@]}")
publish_update cli npm '{"package": "@opencode/cli"}'
publish_update cli opencode "$(jq -n --argjson files "$files" '{files: $files}')"

if [ "$OPENCODE_CHANNEL" != latest ]; then
  node=()
  for target in linux-arm64 linux-x64; do node+=("$archives/opencode2-node-$target.tar.gz"); done
  for target in darwin-arm64 windows-arm64 windows-x64; do node+=("$archives/opencode2-node-$target.zip"); done
  files=$(upload_files "${node[@]}")
  publish_update cli-node npm '{"package": "@opencode/cli-node"}'
  publish_update cli-node opencode "$(jq -n --argjson files "$files" '{files: $files}')"
fi
