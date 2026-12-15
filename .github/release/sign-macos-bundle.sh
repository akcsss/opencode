#!/usr/bin/env bash
# sign-macos-bundle.sh: preflights, signs inside-out with Developer ID (or ad-hoc on dry-run), notarizes,
# staples, and packs a macOS .app or .framework zip with --norsrc. Reusable by sidecar engines and desktop.
. "$(dirname "$0")/lib.sh"

if [ "${1:-}" = --sign-engines-all ]; then
  in_root=${2:?} out_arm64=${3:?} out_x64=${4:?}
  bash "$0" --sign-engines arm64 "$in_root/build-engines-macos-arm64" "$out_arm64" &
  pid_arm64=$!
  bash "$0" --sign-engines x64 "$in_root/build-engines-macos-x64" "$out_x64" &
  pid_x64=$!
  rc=0
  wait "$pid_arm64" || rc=$?
  wait "$pid_x64" || rc=$?
  exit "$rc"
fi

if [ "${1:-}" = --sign-engines ]; then
  arch=${2:?} in=${3:?} out=${4:?}
  if [ "${BROWSER_CEF:-false}" = true ] || [ "${BROWSER_ENGINE:-false}" = true ]; then
    [[ "${CEF_VERSION:-}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "Invalid CEF_VERSION: ${CEF_VERSION:-}"
  fi
  if [ "${BROWSER_ENGINE:-false}" = true ]; then
    [[ "${BROWSER_VERSION:-}" =~ ^[0-9]+(\.[0-9]+){3}$ ]] || die "Invalid BROWSER_VERSION: ${BROWSER_VERSION:-}"
  fi
  if [ "${OFFICE_ENGINE:-false}" = true ]; then
    [[ "${OFFICE_VERSION:-}" =~ ^[0-9]+(\.[0-9]+){3}$ ]] || die "Invalid OFFICE_VERSION: ${OFFICE_VERSION:-}"
  fi
  mkdir -p "$out"
  cef_zip="$out/OpenCode-Browser-CEF-${CEF_VERSION:-}-macos-$arch.zip"
  if [ "${BROWSER_CEF:-false}" = true ]; then
    bash "$0" --input "$in/unsigned-browser-cef-macos-$arch.zip" --bundle "Chromium Embedded Framework.framework" \
      --arch "$arch" --out "$cef_zip" --macho-allowlist "$(printf '%s\n' 'Chromium Embedded Framework' 'Libraries/libcef_sandbox.dylib')"
  fi
  if [ "${BROWSER_ENGINE:-false}" = true ]; then
    if [ "${BROWSER_CEF:-false}" != true ]; then
      cef_zip="$RUNNER_TEMP/live-cef-$arch.zip"
      bash "$release_dir/engine-feed.sh" --resolve-cef "macos-$arch-cef" --cef-version "$CEF_VERSION" --download "$cef_zip" > /dev/null
    fi
    bash "$0" --input "$in/unsigned-browser-wrapper-macos-$arch.zip" --bundle "OpenCode Browser Engine.app" \
      --arch "$arch" --bundle-id co.anomaly.opencode.browser-engine --version "$BROWSER_VERSION" \
      --entitlements "$release_dir/entitlements/browser-engine.plist" --embed-framework "$cef_zip" \
      --out "$out/OpenCode-Browser-Engine-$BROWSER_VERSION-macos-$arch.zip" \
      --split-wrapper-out "$out/OpenCode-Browser-Engine-Wrapper-$BROWSER_VERSION-macos-$arch.zip" \
      --macho-allowlist "$(printf '%s\n' 'Contents/MacOS/opencode-browser-engine' \
        'Contents/Frameworks/opencode-browser-engine Helper.app/Contents/MacOS/opencode-browser-engine Helper' \
        'Contents/Frameworks/opencode-browser-engine Helper (GPU).app/Contents/MacOS/opencode-browser-engine Helper (GPU)' \
        'Contents/Frameworks/opencode-browser-engine Helper (Renderer).app/Contents/MacOS/opencode-browser-engine Helper (Renderer)' \
        'Contents/Frameworks/opencode-browser-engine Helper (Plugin).app/Contents/MacOS/opencode-browser-engine Helper (Plugin)' \
        'Contents/Frameworks/opencode-browser-engine Helper (Alerts).app/Contents/MacOS/opencode-browser-engine Helper (Alerts)')"
  fi
  if [ "${OFFICE_ENGINE:-false}" = true ]; then
    bash "$0" --input "$in/unsigned-office-macos-$arch.zip" --bundle "OpenCode Office Engine.app" \
      --arch "$arch" --bundle-id co.anomaly.opencode.office-engine --version "$OFFICE_VERSION" \
      --out "$out/OpenCode-Office-Engine-$OFFICE_VERSION-macos-$arch.zip" --macho-allowlist "Contents/MacOS/opencode-office-engine"
  fi
  exit 0
fi

if [ "${1:-}" = --sign-desktop-all ]; then
  in_root=${2:?} out_arm64=${3:?} out_x64=${4:?} cli_dir=${5:?}
  command -v zstd > /dev/null || die "zstd is required on PATH"
  [[ "${OPENCODE_VERSION:-}" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]] || die "Invalid OPENCODE_VERSION: ${OPENCODE_VERSION:-}"
  cli_arm64="$cli_dir/opencode-cli-darwin-arm64-$OPENCODE_VERSION.tgz"
  cli_x64="$cli_dir/opencode-cli-darwin-x64-baseline-$OPENCODE_VERSION.tgz"
  bash "$0" --sign-desktop arm64 "$in_root/build-desktop-macos-arm64" "$out_arm64" "$cli_arm64" &
  pid_arm64=$!
  bash "$0" --sign-desktop x64 "$in_root/build-desktop-macos-x64" "$out_x64" "$cli_x64" &
  pid_x64=$!
  rc=0
  wait "$pid_arm64" || rc=$?
  wait "$pid_x64" || rc=$?
  exit "$rc"
fi

if [ "${1:-}" = --sign-desktop ]; then
  arch=${2:?} in=${3:?} out=${4:?} cli_tgz=${5:?}
  command -v zstd > /dev/null || die "zstd is required on PATH"
  [[ "${OPENCODE_VERSION:-}" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]] || die "Invalid OPENCODE_VERSION: ${OPENCODE_VERSION:-}"
  mkdir -p "$out"
  if [ "${OPENCODE_CHANNEL:-dev}" = latest ]; then
    app_name="OpenCode" bundle_id="ai.opencode.desktop"
    desktop_macho_allowlist=$(printf '%s\n' \
      "Contents/MacOS/$app_name" \
      'Contents/Resources/opencode-cli' \
      'Contents/Frameworks/Squirrel.framework/Versions/A/Squirrel' \
      'Contents/Frameworks/Squirrel.framework/Versions/A/Resources/ShipIt')
  else
    app_name="OpenCode Dev" bundle_id="ai.opencode.desktop.dev"
    desktop_macho_allowlist=$(printf '%s\n' \
      "Contents/MacOS/$app_name" \
      'Contents/MacOS/opencode-desktop' \
      'Contents/Resources/opencode-cli' \
      'Contents/Frameworks/Squirrel.framework/Versions/A/Squirrel' \
      'Contents/Frameworks/Squirrel.framework/Versions/A/Resources/ShipIt')
  fi
  bash "$0" --input "$in/unsigned-desktop-macos-$arch.zip" --bundle "$app_name.app" \
    --arch "$arch" --bundle-id "$bundle_id" --executable "$app_name" --version "$OPENCODE_VERSION" \
    --entitlements "$release_dir/entitlements/desktop.plist" \
    --cli-entitlements "$release_dir/entitlements/desktop-cli.plist" \
    --macho-allowlist "$desktop_macho_allowlist" \
    --out "$out/opencode-desktop-mac-$arch.zip" \
    --tar-zst-out "$out/opencode-desktop-mac-$arch.tar.zst" \
    --dmg-out "$out/opencode-desktop-mac-$arch.dmg" \
    --inject-cli-tgz "$cli_tgz"
  exit 0
fi

input="" bundle="" arch="" out="" tar_zst_out="" dmg_out="" bundle_id="" executable="" version="" entitlements="" cli_entitlements=""
embed_framework="" split_wrapper_out="" macho_allowlist="" inject_cli_tgz=""
while [ $# -gt 0 ]; do
  case "$1" in
    --input) input=$2; shift 2 ;;
    --bundle) bundle=$2; shift 2 ;;
    --arch) arch=$2; shift 2 ;;
    --out) out=$2; shift 2 ;;
    --tar-zst-out) tar_zst_out=$2; shift 2 ;;
    --dmg-out) dmg_out=$2; shift 2 ;;
    --bundle-id) bundle_id=$2; shift 2 ;;
    --executable) executable=$2; shift 2 ;;
    --version) version=$2; shift 2 ;;
    --entitlements) entitlements=$2; shift 2 ;;
    --cli-entitlements) cli_entitlements=$2; shift 2 ;;
    --embed-framework) embed_framework=$2; shift 2 ;;
    --split-wrapper-out) split_wrapper_out=$2; shift 2 ;;
    --macho-allowlist) macho_allowlist=$2; shift 2 ;;
    --inject-cli-tgz) inject_cli_tgz=$2; shift 2 ;;
    *) die "Unknown sign-macos-bundle.sh option: $1" ;;
  esac
done

[ -n "$input" ] && [ -f "$input" ] || die "Missing --input zip: $input"
[ -n "$bundle" ] && [ -n "$out" ] || die "Missing --bundle or --out"
[[ "$arch" = arm64 || "$arch" = x64 ]] || die "Unsupported --arch '$arch' (expected arm64 or x64)"
expected_cpu=$([ "$arch" = arm64 ] && echo arm64 || echo x86_64)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Strictly validates an untrusted macOS bundle zip under APFS case/NFD-insensitive equivalence
# and extracts it in 3 safe phases (directories, O_NOFOLLOW regular files, verified symlinks last)
# without calling /usr/bin/ditto -x -k.
extract_zip_safely() {
  python3 - "$1" "$2" "$3" <<'PY' || die "Unsafe zip archive: $1"
import os, posixpath, shutil, sys, unicodedata, zipfile

zpath, dest, root = sys.argv[1], sys.argv[2], sys.argv[3].rstrip("/")
BAD_CATS = frozenset({"Cc", "Cf", "Cs", "Co", "Cn"})


def fold(p):
    return unicodedata.normalize("NFD", p).casefold()


def check_chars(s, label):
    if not s or "\\" in s or "\x00" in s or s.startswith("/"):
        sys.exit(f"unsafe {label}: {s!r}")
    for ch in s:
        if unicodedata.category(ch) in BAD_CATS:
            sys.exit(f"disallowed Unicode U+{ord(ch):04X} in {label}: {s!r}")


with zipfile.ZipFile(zpath) as zf:
    infos = zf.infolist()
    if not infos:
        sys.exit("empty zip")

    seen_folded = {}
    dir_folded = {}
    dirs = []
    regs = []
    symlinks = []
    symlinks_folded = {}
    regs_folded = set()
    root_folded = fold(root)

    for info in infos:
        fn = info.filename
        check_chars(fn, "path")
        ftype = (info.external_attr >> 16) & 0o170000
        if ftype not in (0, 0o100000, 0o040000, 0o120000):
            sys.exit(f"disallowed file type {oct(ftype)}: {fn}")

        is_dir = (ftype == 0o040000) or (ftype == 0 and fn.endswith("/"))
        is_symlink = ftype == 0o120000
        if is_dir:
            if fn.endswith("//"):
                sys.exit(f"unsafe trailing slashes: {fn}")
            norm = fn[:-1] if fn.endswith("/") else fn
        else:
            if fn.endswith("/"):
                sys.exit(f"non-directory entry ends with slash: {fn}")
            norm = fn

        parts = norm.split("/")
        if any(p in ("", ".", "..") for p in parts):
            sys.exit(f"unsafe segment: {fn}")

        if fold(parts[0]) == "__macosx":
            if is_symlink or ftype not in (0, 0o100000, 0o040000):
                sys.exit(f"disallowed __MACOSX entry type {oct(ftype)}: {fn}")
            continue

        nf = fold(norm)
        if nf != root_folded and not nf.startswith(root_folded + "/"):
            sys.exit(f"outside bundle root '{root}': {fn}")
        if parts[0] != root:
            sys.exit(f"mismatched bundle root casing '{parts[0]}' (expected '{root}'): {fn}")

        if nf in seen_folded:
            sys.exit(f"duplicate or case/NFD-colliding entry: '{fn}' collides with '{seen_folded[nf]}'")
        seen_folded[nf] = norm

        if is_symlink:
            try:
                target = zf.read(info).decode("utf-8", "strict")
            except UnicodeDecodeError:
                sys.exit(f"non-UTF-8 symlink target: {fn}")
            check_chars(target, "symlink target")
            if not any(fold(p).endswith(".framework") for p in parts[:-1]):
                sys.exit(f"disallowed symlink outside framework: {fn} -> {target}")
            symlinks.append((norm, target))
            symlinks_folded[nf] = (norm, target)
        elif is_dir:
            dirs.append((norm, info))
            dir_folded[nf] = norm
        else:
            regs.append((norm, info))
            regs_folded.add(nf)

    if not seen_folded:
        sys.exit("no bundle entries in zip")

    # Reject any entry traversing a symlink or regular file, or conflicting implicit parent dir casing (under fold).
    for norm in seen_folded.values():
        parts = norm.split("/")
        for i in range(1, len(parts)):
            anc = "/".join(parts[:i])
            af = fold(anc)
            if af in symlinks_folded:
                sys.exit(f"entry traverses symlink '{symlinks_folded[af][0]}': {norm}")
            if af in regs_folded:
                sys.exit(f"entry nested under regular file '{anc}': {norm}")
            if af in dir_folded and dir_folded[af] != anc:
                sys.exit(f"case/NFD-colliding parent directory '{anc}' vs '{dir_folded[af]}'")
            dir_folded[af] = anc

    # Resolve every symlink target component-by-component under fold(p); every step must stay inside
    # the symlink's own innermost .framework directory.
    for link_path, target in symlinks:
        lparts = link_path.split("/")
        fw_idx = -1
        for idx in range(len(lparts) - 2, -1, -1):
            if fold(lparts[idx]).endswith(".framework"):
                fw_idx = idx
                break
        if fw_idx < 0:
            sys.exit(f"disallowed symlink outside framework: {link_path} -> {target}")
        fw_parts = lparts[: fw_idx + 1]
        fw_folded = [fold(p) for p in fw_parts]
        cur_parts = lparts[:-1]
        pending = list(reversed(target.split("/")))
        hops = 0
        while pending:
            seg = pending.pop()
            if seg in ("", "."):
                continue
            if seg == "..":
                if len(cur_parts) <= len(fw_parts):
                    sys.exit(f"escaping symlink: {link_path} -> {target}")
                cur_parts.pop()
            else:
                cur_parts.append(seg)
                joined_f = fold("/".join(cur_parts))
                if joined_f in symlinks_folded:
                    hops += 1
                    if hops > 16:
                        sys.exit(f"symlink cycle/depth exceeded: {link_path} -> {target}")
                    cur_parts.pop()
                    for part in reversed(symlinks_folded[joined_f][1].split("/")):
                        pending.append(part)
            cur_folded = [fold(p) for p in cur_parts]
            if len(cur_folded) < len(fw_folded) or cur_folded[: len(fw_folded)] != fw_folded:
                sys.exit(f"escaping symlink: {link_path} -> {target}")

    # 3-phase safe extraction: (1) directories, (2) O_NOFOLLOW regular files, (3) verified symlinks last.
    os.makedirs(dest, exist_ok=True)
    dest_real = os.path.realpath(dest)

    def ensure_real_dir(parts):
        cur = dest_real
        for part in parts:
            cur = os.path.join(cur, part)
            if os.path.lexists(cur):
                if os.path.islink(cur) or not os.path.isdir(cur):
                    sys.exit(f"refusing to traverse non-directory or symlink during extraction: {cur}")
            else:
                os.mkdir(cur, 0o755)
        return cur

    # Phase 1: directories
    dirs.sort(key=lambda item: (item[0].count("/"), item[0]))
    for norm, _info in dirs:
        ensure_real_dir(norm.split("/"))

    # Phase 2: regular files (O_CREAT | O_EXCL | O_NOFOLLOW)
    open_flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_BINARY", 0)
    regs.sort(key=lambda item: item[0])
    for norm, info in regs:
        parts = norm.split("/")
        parent = ensure_real_dir(parts[:-1])
        out_path = os.path.join(parent, parts[-1])
        if os.path.lexists(out_path):
            sys.exit(f"refusing to overwrite existing path: {out_path}")
        fd = os.open(out_path, open_flags, 0o644)
        try:
            with os.fdopen(fd, "wb") as out_f, zf.open(info, "r") as in_f:
                shutil.copyfileobj(in_f, out_f, 1024 * 1024)
        except Exception:
            if os.path.lexists(out_path):
                os.unlink(out_path)
            raise
        perm = (info.external_attr >> 16) & 0o777
        if perm:
            os.chmod(out_path, perm)

    # Phase 3: verified symlinks last
    symlinks.sort(key=lambda item: item[0])
    for norm, target in symlinks:
        parts = norm.split("/")
        parent = ensure_real_dir(parts[:-1])
        out_path = os.path.join(parent, parts[-1])
        if os.path.lexists(out_path):
            sys.exit(f"refusing to overwrite existing path with symlink: {out_path}")
        os.symlink(target, out_path)
PY
}

check_tree_safety() {
  local root_dir=$1 special
  special=$(find "$root_dir" ! -type d ! -type f ! -type l)
  [ -z "$special" ] || die "Unexpected special files in $root_dir: $special"
  python3 - "$root_dir" <<'PY' || die "Broken or escaping symlink in $root_dir"
import os, sys
root = os.path.realpath(sys.argv[1])
for dp, dns, fns in os.walk(root, followlinks=False):
    for n in dns + fns:
        p = os.path.join(dp, n)
        if os.path.islink(p):
            raw = os.readlink(p)
            tgt = os.path.realpath(p)
            if os.path.isabs(raw) or not os.path.exists(tgt) or os.path.commonpath([root, tgt]) != root:
                sys.exit(f"bad symlink: {p} -> {raw}")
PY
}

check_macho() {
  local root_dir=$1 allow=$2 found expected rel cpu
  found=$(cd "$root_dir" && find . -type f -print0 | while IFS= read -r -d '' f; do
    if file -b "$f" | grep -q 'Mach-O'; then printf '%s\n' "${f#./}"; fi
  done | LC_ALL=C sort)
  if [ -n "$allow" ]; then
    expected=$(printf '%s\n' "$allow" | sed '/^[[:space:]]*$/d' | LC_ALL=C sort)
    [ "$found" = "$expected" ] || die "Mach-O allowlist mismatch in $(basename "$root_dir"): expected=[$expected] found=[$found]"
  fi
  while IFS= read -r rel; do
    [ -n "$rel" ] || continue
    cpu=$(lipo -archs "$root_dir/$rel")
    [ "$cpu" = "$expected_cpu" ] || die "$rel has arch '$cpu', expected '$expected_cpu'"
  done <<< "$found"
}

check_plist() {
  local plist=$1 eid=$2 eexe=$3 ever=$4 ebuild=${5:-}
  [ -f "$plist" ] && [ ! -L "$plist" ] || die "Missing Info.plist: $plist"
  [ -z "$eid" ] || [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist")" = "$eid" ] || die "$plist CFBundleIdentifier != $eid"
  [ -z "$eexe" ] || [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$plist")" = "$eexe" ] || die "$plist CFBundleExecutable != $eexe"
  [ -z "$ever" ] || [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")" = "$ever" ] || die "$plist CFBundleShortVersionString != $ever"
  if [ -n "$ebuild" ]; then
    [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")" = "$ebuild" ] || die "$plist CFBundleVersion != $ebuild"
  elif [ -n "$ever" ]; then
    [ -n "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")" ] || die "$plist CFBundleVersion is empty"
  fi
}

mkdir -p "$work/in"
extract_zip_safely "$input" "$work/in" "$bundle"
target="$work/in/$bundle"
[ -d "$target" ] && [ ! -L "$target" ] && [ "$(find "$work/in" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')" = 1 ] ||
  die "Archive $input must contain exactly one top-level directory '$bundle'"
check_tree_safety "$target"
if [ -n "$inject_cli_tgz" ]; then
  [ -f "$inject_cli_tgz" ] || die "Missing --inject-cli-tgz archive: $inject_cli_tgz"
  [ ! -e "$target/Contents/Resources/opencode-cli" ] ||
    die "Bundle already contains Contents/Resources/opencode-cli when injecting CLI"
  [[ "${OPENCODE_VERSION:-}" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]] || die "Invalid OPENCODE_VERSION: ${OPENCODE_VERSION:-}"
  validate_cli_tarball "$inject_cli_tgz" "package/bin/opencode"
  mkdir -p "$target/Contents/Resources"
  /usr/bin/tar -xzqOf "$inject_cli_tgz" package/bin/opencode > "$work/opencode-cli"
  [ -s "$work/opencode-cli" ] || die "Empty opencode binary in $inject_cli_tgz"
  chmod 0755 "$work/opencode-cli"
  file -b "$work/opencode-cli" | grep -q '^Mach-O' || die "Injected CLI is not a Mach-O binary"
  cli_cpu=$(lipo -archs "$work/opencode-cli")
  [ "$cli_cpu" = "$expected_cpu" ] || die "Injected CLI arch '$cli_cpu', expected '$expected_cpu'"
  mv "$work/opencode-cli" "$target/Contents/Resources/opencode-cli"
  printf '%s\n' "$OPENCODE_VERSION" > "$target/Contents/Resources/opencode-cli.version"
fi

if [ "$bundle" = "OpenCode Browser Engine.app" ]; then
  check_plist "$target/Contents/Info.plist" "${bundle_id:-co.anomaly.opencode.browser-engine}" "opencode-browser-engine" "$version" "$version"
  expected_helpers=$(printf '%s\n' \
    'Contents/Frameworks/opencode-browser-engine Helper (Alerts).app' \
    'Contents/Frameworks/opencode-browser-engine Helper (GPU).app' \
    'Contents/Frameworks/opencode-browser-engine Helper (Plugin).app' \
    'Contents/Frameworks/opencode-browser-engine Helper (Renderer).app' \
    'Contents/Frameworks/opencode-browser-engine Helper.app' | LC_ALL=C sort)
  found_helpers=$(cd "$target" && find . -mindepth 1 -name '*.app' -print | sed 's|^\./||' | LC_ALL=C sort)
  [ "$found_helpers" = "$expected_helpers" ] || die "Helper .app mismatch: $found_helpers"
  for pair in "Helper:helper" "Helper (GPU):helper-gpu" "Helper (Renderer):helper-renderer" "Helper (Plugin):helper-plugin" "Helper (Alerts):helper-alerts"; do
    hsuf=${pair%%:*} hid=${pair#*:} hname="opencode-browser-engine $hsuf"
    happ="$target/Contents/Frameworks/$hname.app"
    check_plist "$happ/Contents/Info.plist" "co.anomaly.opencode.browser-engine.$hid" "$hname" "$version" "$version"
    [ -f "$happ/Contents/MacOS/$hname" ] && [ ! -L "$happ/Contents/MacOS/$hname" ] || die "Missing helper binary: $hname"
  done
  [ -z "$embed_framework" ] || [ ! -e "$target/Contents/Frameworks/Chromium Embedded Framework.framework" ] ||
    die "Wrapper bundle must not already contain Chromium Embedded Framework.framework"
elif [ "$bundle" = "OpenCode Office Engine.app" ]; then
  check_plist "$target/Contents/Info.plist" "${bundle_id:-co.anomaly.opencode.office-engine}" "opencode-office-engine" "$version" "$version"
  [ -z "$(find "$target" ! -type d ! -type f)" ] || die "Office engine bundle must not contain symlinks"
  found_files=$(cd "$target" && find . -type f -print | sed 's|^\./||' | LC_ALL=C sort)
  [ "$found_files" = "$(printf 'Contents/Info.plist\nContents/MacOS/opencode-office-engine')" ] || die "Unexpected files in Office Engine: $found_files"
elif [ -n "$bundle_id" ] || [ -n "$executable" ] || [ -n "$version" ]; then
  check_plist "$target/Contents/Info.plist" "$bundle_id" "$executable" "$version"
  if [ -d "$target/Contents/Frameworks/Squirrel.framework" ]; then
    check_plist "$target/Contents/Frameworks/Squirrel.framework/Versions/A/Resources/Info.plist" \
      "${bundle_id:+$bundle_id.squirrel-bridge}" "Squirrel" "1.0" "1"
  fi
fi
check_macho "$target" "$macho_allowlist"

embedded_dest="" fw_src=""
if [ -n "$embed_framework" ]; then
  [ -f "$embed_framework" ] || die "Missing --embed-framework zip: $embed_framework"
  fw_name="Chromium Embedded Framework.framework"
  mkdir -p "$work/fw_in"
  extract_zip_safely "$embed_framework" "$work/fw_in" "$fw_name"
  fw_src="$work/fw_in/$fw_name"
  [ -d "$fw_src" ] && [ ! -L "$fw_src" ] && [ "$(find "$work/fw_in" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')" = 1 ] ||
    die "Embedded framework zip must hold exactly $fw_name"
  check_tree_safety "$fw_src"
  check_macho "$fw_src" "$(printf 'Chromium Embedded Framework\nLibraries/libcef_sandbox.dylib')"
  if ! dry_run; then codesign --verify --deep --strict --verbose=2 "$fw_src"; fi
  embedded_dest="$target/Contents/Frameworks/$fw_name"
  mkdir -p "$target/Contents/Frameworks"
  /usr/bin/ditto "$fw_src" "$embedded_dest"
fi

identity=- timestamp=--timestamp=none keychain_args=()
if ! dry_run; then
  identity=$(security find-identity -v -p codesigning build.keychain | sed -n 's/.*"\(Developer ID Application:.*\)"/\1/p' | head -n 1)
  [ -n "$identity" ] || die "Developer ID Application identity not found in build.keychain"
  timestamp=--timestamp
  keychain_args=(--keychain build.keychain)
fi

do_sign() {
  local path=$1 ent=${2:-}
  if [ -n "$ent" ]; then
    codesign --force "$timestamp" --options runtime ${keychain_args[@]+"${keychain_args[@]}"} --entitlements "$ent" --sign "$identity" "$path"
  else
    codesign --force "$timestamp" --options runtime ${keychain_args[@]+"${keychain_args[@]}"} --sign "$identity" "$path"
  fi
}

submit_notary() {
  local archive=$1 key="$work/notary.p8" out_json="$work/notary.json" id status
  [ -n "${APPLE_NOTARY_KEY:-}" ] && [ -n "${APPLE_NOTARY_KEY_ID:-}" ] && [ -n "${APPLE_NOTARY_ISSUER_ID:-}" ] ||
    die "APPLE_NOTARY_KEY, APPLE_NOTARY_KEY_ID, and APPLE_NOTARY_ISSUER_ID are required"
  (umask 077; printf '%s\n' "$APPLE_NOTARY_KEY" > "$key")
  xcrun notarytool submit "$archive" --key "$key" --key-id "$APPLE_NOTARY_KEY_ID" --issuer "$APPLE_NOTARY_ISSUER_ID" \
    --wait --timeout 45m --output-format json > "$out_json"
  id=$(jq -r '.id // empty' "$out_json") status=$(jq -r '.status // empty' "$out_json")
  if [ "$status" != Accepted ]; then
    [ -z "$id" ] || xcrun notarytool log "$id" --key "$key" --key-id "$APPLE_NOTARY_KEY_ID" --issuer "$APPLE_NOTARY_ISSUER_ID" >&2 || true
    rm -f "$key"
    die "Apple notarization failed for $(basename "$archive") (status=$status id=$id)"
  fi
  rm -f "$key"
  echo "ok - notarized $(basename "$archive") (id=$id)"
}

if [[ "$bundle" == *.framework ]]; then
  main_fw_bin="$target/${bundle%.framework}"
  find "$target" -type f -print0 | while IFS= read -r -d '' f; do
    if [ "$f" != "$main_fw_bin" ] && file -b "$f" | grep -q 'Mach-O'; then do_sign "$f"; fi
  done
  do_sign "$target"
  codesign --verify --deep --strict --verbose=2 "$target"
  mkdir -p "$(dirname "$out")"; rm -f "$out"
  /usr/bin/ditto -c -k --norsrc --keepParent "$target" "$out"
  if ! dry_run; then submit_notary "$out"; fi
  exit 0
fi

# Sign .app deepest-first while leaving an already-signed embedded framework untouched.
# Defined as a function so macOS /bin/bash 3.2 does not misparse `case ...)` inside `< <(...)`.
list_sign_items() {
  local prune_path="${embedded_dest:-/__none__}" f app_dir app_exe fw_parent fw_ver_dir fw_bundle
  {
    find "$target/Contents" \( -path "$prune_path" -prune \) -o -type f -print0 | while IFS= read -r -d '' f; do
      case "$f" in
        *.app/Contents/MacOS/*)
          app_dir=${f%/Contents/MacOS/*}
          app_exe=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$app_dir/Contents/Info.plist" 2>/dev/null || true)
          if [ -n "$app_exe" ] && [ "$f" = "$app_dir/Contents/MacOS/$app_exe" ]; then
            continue
          fi
          ;;
        *.framework/Versions/*/*)
          fw_parent=${f%/*}; fw_ver_dir=${fw_parent%/*}; fw_bundle=${fw_ver_dir%/*}
          if [ "${fw_ver_dir##*/}" = Versions ] && [ "${fw_bundle##*/}" = "${f##*/}.framework" ]; then
            continue
          fi
          ;;
      esac
      if file -b "$f" | grep -q 'Mach-O'; then printf '%s\n' "$f"; fi
    done
    find "$target/Contents" \( -path "$prune_path" -prune \) -o -type d \( -name '*.app' -o -name '*.framework' \) -print
  } | awk -F/ '{ print NF "\t" $0 }' | sort -t "$(printf '\t')" -k1,1nr | cut -f2-
}
while IFS= read -r item; do
  [ -n "$item" ] || continue
  if [ "$item" = "$target/Contents/Resources/opencode-cli" ] && [ -n "$cli_entitlements" ]; then
    do_sign "$item" "$cli_entitlements"
  elif [[ "$item" == *.app ]]; then
    do_sign "$item" "$entitlements"
  else
    do_sign "$item"
  fi
done < <(list_sign_items)
do_sign "$target" "$entitlements"
codesign --verify --deep --strict --verbose=2 "$target"

if ! dry_run; then
  /usr/bin/ditto -c -k --norsrc --keepParent "$target" "$work/notarize.zip"
  submit_notary "$work/notarize.zip"
  xcrun stapler staple "$target"
  xcrun stapler validate "$target"
  spctl --assess --type execute --verbose=2 "$target"
fi

mkdir -p "$(dirname "$out")"; rm -f "$out"
/usr/bin/ditto -c -k --norsrc --keepParent "$target" "$out"

if [ -n "$tar_zst_out" ]; then
  mkdir -p "$(dirname "$tar_zst_out")"; rm -f "$tar_zst_out"
  zstd_level=$([ "${OPENCODE_CHANNEL:-dev}" = latest ] && echo 19 || echo 3)
  COPYFILE_DISABLE=1 /usr/bin/tar --format paxr --no-xattrs --no-mac-metadata -C "$work/in" -cf - "$bundle" | zstd -T0 -"$zstd_level" -q -o "$tar_zst_out"
fi

if [ -n "$dmg_out" ]; then
  mkdir -p "$(dirname "$dmg_out")" "$work/dmg"; rm -f "$dmg_out"
  /usr/bin/ditto "$target" "$work/dmg/$bundle"
  ln -s /Applications "$work/dmg/Applications"
  for try in 1 2 3; do
    hdiutil create -quiet -fs APFS -format ULFO -volname "${bundle%.app}" -srcfolder "$work/dmg" -ov "$dmg_out" && break
    rm -f "$dmg_out"
    [ "$try" != 3 ] || die "hdiutil create failed for $dmg_out"
    sleep 2
  done
  if ! dry_run; then
    codesign --force --timestamp ${keychain_args[@]+"${keychain_args[@]}"} --sign "$identity" "$dmg_out"
    submit_notary "$dmg_out"
    xcrun stapler staple "$dmg_out"
    xcrun stapler validate "$dmg_out"
  fi
fi

if [ -n "$split_wrapper_out" ]; then
  [ -n "$embedded_dest" ] || die "--split-wrapper-out requires --embed-framework"
  rm -rf "$embedded_dest"
  grep -Fq '<key>Frameworks/Chromium Embedded Framework.framework</key>' "$target/Contents/_CodeSignature/CodeResources" ||
    die "Wrapper CodeResources does not seal Frameworks/Chromium Embedded Framework.framework"
  mkdir -p "$(dirname "$split_wrapper_out")"; rm -f "$split_wrapper_out"
  /usr/bin/ditto -c -k --norsrc --keepParent "$target" "$split_wrapper_out"
  # Rejoin sanity check: cloning cached CEF back into the split wrapper must verify identically.
  mkdir -p "$work/rejoin"
  /usr/bin/ditto -x -k --norsrc "$split_wrapper_out" "$work/rejoin"
  cp -cR "$fw_src" "$work/rejoin/$bundle/Contents/Frameworks/Chromium Embedded Framework.framework" 2>/dev/null ||
    /usr/bin/ditto "$fw_src" "$work/rejoin/$bundle/Contents/Frameworks/Chromium Embedded Framework.framework"
  codesign --verify --deep --strict "$work/rejoin/$bundle"
  if ! dry_run; then xcrun stapler validate "$work/rejoin/$bundle"; fi
  echo "ok - verified split wrapper rejoin ($bundle, $arch)"
fi
