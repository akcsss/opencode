#!/usr/bin/env bash
# publish-github-release.sh <dir>...: attaches the CLI archives and desktop builds in the given artifact dirs, plus
# a SHA256SUMS, to the v<version> GitHub release with OPENCODE_RELEASE_NOTES. Immutable releases lock assets once
# published, so they go to a draft first. Re-running against an already-published immutable release verifies every
# staged asset filename, exact byte size, and GitHub SHA-256 digest (including SHA256SUMS) against the published release.
. "$(dirname "$0")/lib.sh"

assets=$(mktemp -d)
trap 'rm -rf "$assets" "$assets.md" "$assets.err"' EXIT
expected_dirs="build-archives sign-macos sign-windows sign-desktop-macos-arm64 sign-desktop-macos-x64 sign-desktop-windows build-desktop-linux-x64 build-desktop-linux-arm64"
seen_dirs=" "
for dir in "$@"; do
  [ -d "$dir" ] || die "Release artifact path is not a directory: $dir"
  dname=$(basename "$dir")
  case "$seen_dirs" in
    *" $dname "*) die "Duplicate release artifact directory: $dname" ;;
  esac
  seen_dirs+="$dname "
  case "$dname" in
    build-archives)
      allow=(
        opencode-linux-arm64.tar.gz
        opencode-linux-x64.tar.gz
        opencode-linux-x64-baseline.tar.gz
        opencode-linux-arm64-musl.tar.gz
        opencode-linux-x64-musl.tar.gz
        opencode-linux-x64-baseline-musl.tar.gz
      )
      ;;
    sign-macos)
      allow=(opencode-darwin-arm64.zip opencode-darwin-x64.zip opencode-darwin-x64-baseline.zip)
      ;;
    sign-windows)
      allow=(opencode-windows-arm64.zip opencode-windows-x64.zip opencode-windows-x64-baseline.zip)
      ;;
    sign-desktop-macos-arm64)
      allow=(opencode-desktop-mac-arm64.zip opencode-desktop-mac-arm64.dmg)
      ;;
    sign-desktop-macos-x64)
      allow=(opencode-desktop-mac-x64.zip opencode-desktop-mac-x64.dmg)
      ;;
    sign-desktop-windows)
      allow=(opencode-desktop-win-x64.exe opencode-desktop-win-arm64.exe)
      ;;
    build-desktop-linux-x64)
      allow=(opencode-desktop-linux-x86_64.AppImage opencode-desktop-linux-amd64.deb opencode-desktop-linux-x86_64.rpm)
      ;;
    build-desktop-linux-arm64)
      allow=(opencode-desktop-linux-arm64.AppImage opencode-desktop-linux-arm64.deb opencode-desktop-linux-aarch64.rpm)
      ;;
    *)
      die "Unexpected release artifact directory: $dname"
      ;;
  esac
  for f in "${allow[@]}"; do
    src="$dir/$f"
    [ -f "$src" ] && [ ! -L "$src" ] && [ -s "$src" ] || die "Missing expected release asset $dname/$f"
    [ ! -e "$assets/$f" ] || die "Duplicate release asset basename: $f"
    cp "$src" "$assets/$f"
  done
done
for req_dir in $expected_dirs; do
  case "$seen_dirs" in
    *" $req_dir "*) ;;
    *) die "Missing required release artifact directory: $req_dir" ;;
  esac
done
(export LC_ALL=C; cd "$assets" && sha256 -- * > SHA256SUMS && cat SHA256SUMS)
printf '%s\n' "${OPENCODE_RELEASE_NOTES:-}" > "$assets.md"
if dry_run; then exit 0; fi

tag="v$OPENCODE_VERSION"
# Stable releases become GitHub's Latest release; pr builds never do.
latest=false
if [ "$OPENCODE_CHANNEL" = latest ]; then latest=true; fi

build_expected_assets() {
  shopt -s nullglob
  local f h
  for f in "$assets"/*; do
    [ -f "$f" ] || continue
    h=$(sha256 "$f" | cut -c1-64) || die "Failed to hash $f"
    jq -n --arg name "$(basename "$f")" --argjson size "$(size "$f")" --arg digest "sha256:$h" '{name: $name, size: $size, digest: $digest}'
  done | jq -cs '.'
}

verify_release_assets() {
  local label=$1 json=$2 expected_json=$3 mismatch
  mismatch=$(jq -r --argjson expected "$expected_json" '
    if (.assets | type) != "array" then "malformed .assets"
    elif (.assets | all(type == "object" and (.name | type) == "string" and (.size | type) == "number") | not) then "malformed .assets entry"
    elif ($expected | length) <= 1 then "no staged release assets"
    elif ($expected | map(.name) | index("SHA256SUMS")) == null then "missing local SHA256SUMS"
    elif (.assets | map(.name) | index("SHA256SUMS")) == null then "missing remote SHA256SUMS"
    else
      (.assets | map(.name)) as $rnames
      | ($expected | map(.name)) as $enames
      | (.assets | map({key: .name, value: {size: .size, digest: (.digest // "")}}) | from_entries) as $remote
      | ($expected | map({key: .name, value: .}) | from_entries) as $exp_map
      | [
          (if ($rnames | length) != ($rnames | unique | length) then "duplicate-remote-asset" else empty end),
          (if ($rnames | length) != ($enames | length) then "count(remote=\($rnames | length),local=\($enames | length))" else empty end),
          ($rnames[] | . as $n | select($exp_map | has($n) | not) | "unexpected:\($n)"),
          ($expected[] | . as $e |
            if ($remote | has($e.name) | not) then "missing:\($e.name)"
            elif $remote[$e.name].size != $e.size then "size:\($e.name)(remote=\($remote[$e.name].size),local=\($e.size))"
            elif $remote[$e.name].digest != $e.digest then "digest:\($e.name)(remote=\($remote[$e.name].digest),local=\($e.digest))"
            else empty end
          )
        ] | join(", ")
    end
  ' <<< "$json" | tr -d '\r') || die "Could not verify assets on $label GitHub release $tag"
  [ -z "$mismatch" ] || die "$label GitHub release $tag does not match staged assets: $mismatch"
}

expected=$(build_expected_assets)
view_rc=0
release_json=$(gh release view "$tag" --json isDraft,assets 2>"$assets.err") || view_rc=$?
if [ "$view_rc" = 0 ]; then
  is_draft=$(jq -er 'if (.isDraft | type) == "boolean" then (.isDraft | tostring) else error("missing isDraft") end' <<< "$release_json" | tr -d '\r') ||
    die "Could not parse release state for $tag"
  if [ "$is_draft" = false ]; then
    verify_release_assets "Published immutable" "$release_json" "$expected"
    echo "already published immutable GitHub release $tag (exact asset set, sizes, and sha256 digests verified)"
    exit 0
  fi
  # Delete any stale draft release so no pre-existing unverified assets, title, or notes survive into the immutable release.
  gh release delete "$tag" --yes
  gh release create "$tag" --draft --verify-tag --latest=false --title "$tag" --notes-file "$assets.md"
else
  view_err=$(cat "$assets.err" 2>/dev/null || true)
  if (shopt -s nocasematch; [[ "$view_err $release_json" == *"release not found"* || "$view_err $release_json" == *"http 404"* ]]); then
    gh release create "$tag" --draft --verify-tag --latest=false --title "$tag" --notes-file "$assets.md"
  else
    die "Could not inspect GitHub release $tag (exit $view_rc): ${view_err:-$release_json}"
  fi
fi
gh release upload "$tag" "$assets"/* --clobber
draft_json=$(gh release view "$tag" --json assets) || die "Could not inspect draft GitHub release $tag after upload"
verify_release_assets "Draft" "$draft_json" "$expected"
gh release edit "$tag" --draft=false --latest="$latest"
