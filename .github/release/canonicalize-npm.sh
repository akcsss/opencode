#!/usr/bin/env bash
# canonicalize-npm.sh [--print-package-json <tgz> | <file-or-dir>...]:
# Strictly validates each npm .tgz raw gzip/tar stream against parser-differential attacks (multi-member gzip,
# trailing bytes, lone-zero-block smuggling, non-USTAR headers/checksums, GNU sparse / conflicting PAX headers,
# symlinks, case/NFD collisions, root *.gyp / bundled node_modules / gypfile / bundleDependencies) and:
# - in default mode, atomically rewrites each tarball as a deterministic pure-USTAR canonical .tgz and re-verifies it;
# - in --print-package-json <tgz> mode, enforces strict canonical USTAR format and writes verified package/package.json bytes to stdout.
. "$(dirname "$0")/lib.sh"

[ "$#" -gt 0 ] || die "Usage: canonicalize-npm.sh --print-package-json <tgz> | <tgz-or-dir>..."

python3 - "$@" <<'PY' || die "npm tarball validation/canonicalization failed"
import glob
import gzip
import io
import json
import os
import re
import sys
import tarfile
import tempfile
import unicodedata
import zlib

ZERO_BLOCK = b"\x00" * 512
MAX_TAR_BYTES = 1024 * 1024 * 1024
ALLOWED_PAX_KEYS = frozenset({"path", "mtime", "atime", "ctime", "size", "uid", "gid", "uname", "gname"})
BAD_UNICODE_CATS = frozenset({"Cc", "Cf", "Cs", "Co", "Cn"})
STRICT_CHECKSUM_RE = re.compile(rb"^[0-7]{6}\x00 $")


def fail(msg):
    sys.stderr.write(f"::error::{msg}\n")
    sys.exit(1)


def fold(p):
    return unicodedata.normalize("NFD", p).casefold()


def parse_octal(field, label, path):
    s = field.rstrip(b"\x00 ").lstrip(b" ")
    if not s:
        return 0
    if not all(48 <= b <= 55 for b in s):
        fail(f"Non-octal tar {label} in {path}: {field!r}")
    return int(s, 8)


def verify_checksum(block, path, strict_canonical=False):
    chk_field = block[148:156]
    if strict_canonical:
        if not STRICT_CHECKSUM_RE.fullmatch(chk_field):
            fail(f"Non-canonical tar checksum field in {path}: {chk_field!r}")
        expected = int(chk_field[:6], 8)
    else:
        chk_raw = chk_field.rstrip(b"\x00 ").lstrip(b" ")
        if not chk_raw or not all(48 <= b <= 55 for b in chk_raw):
            fail(f"Invalid tar checksum field in {path}")
        expected = int(chk_raw, 8)
    unsigned_sum = sum(block[:148]) + 8 * 32 + sum(block[156:])
    if strict_canonical:
        if expected != unsigned_sum:
            fail(f"Canonical tar header checksum mismatch in {path}: got {expected}, computed {unsigned_sum}")
        return
    signed_sum = (
        sum(b if b < 128 else b - 256 for b in block[:148])
        + 8 * 32
        + sum(b if b < 128 else b - 256 for b in block[156:])
    )
    if expected != unsigned_sum and expected != signed_sum:
        fail(f"Tar header checksum mismatch in {path}: got {expected}, computed {unsigned_sum}/{signed_sum}")


def parse_pax(data, path):
    pax = {}
    pos = 0
    n = len(data)
    while pos < n:
        sp = data.find(b" ", pos)
        if sp <= pos:
            fail(f"Malformed PAX record in {path}")
        len_b = data[pos:sp]
        if not all(48 <= b <= 57 for b in len_b):
            fail(f"Invalid PAX record length in {path}")
        rec_len = int(len_b)
        if rec_len < (sp - pos + 3) or pos + rec_len > n:
            fail(f"Out-of-bounds PAX record length in {path}")
        if data[pos + rec_len - 1 : pos + rec_len] != b"\n":
            fail(f"PAX record missing trailing newline in {path}")
        body = data[sp + 1 : pos + rec_len - 1]
        eq = body.find(b"=")
        if eq <= 0:
            fail(f"PAX record missing key=value in {path}")
        try:
            key = body[:eq].decode("utf-8", "strict")
            val = body[eq + 1 :].decode("utf-8", "strict")
        except UnicodeDecodeError:
            fail(f"Non-UTF-8 PAX record in {path}")
        if key.startswith("GNU.") or key not in ALLOWED_PAX_KEYS:
            fail(f"Disallowed PAX keyword '{key}' in {path}")
        if key in pax:
            fail(f"Duplicate/conflicting PAX keyword '{key}' in {path}")
        pax[key] = val
        pos += rec_len
    return pax


def validate_path(raw_path, is_dir, path):
    if not raw_path or "\x00" in raw_path or "\\" in raw_path or raw_path.startswith("/"):
        fail(f"Unsafe tar path in {path}: {raw_path!r}")
    for ch in raw_path:
        if unicodedata.category(ch) in BAD_UNICODE_CATS:
            fail(f"Disallowed Unicode character U+{ord(ch):04X} in {path}: {raw_path!r}")
    if is_dir:
        if raw_path.endswith("//"):
            fail(f"Unsafe trailing slashes in {path}: {raw_path!r}")
        norm = raw_path[:-1] if raw_path.endswith("/") else raw_path
    else:
        if raw_path.endswith("/"):
            fail(f"Regular file path ends with slash in {path}: {raw_path!r}")
        norm = raw_path
    parts = norm.split("/")
    if any(p in ("", ".", "..") for p in parts):
        fail(f"Unsafe tar path segment in {path}: {raw_path!r}")
    if parts[0] != "package":
        fail(f"Tar entry outside package/ in {path}: {raw_path!r}")
    parts_folded = [fold(p) for p in parts]
    if len(parts_folded) == 2 and parts_folded[1].endswith(".gyp"):
        fail(f"Disallowed native gypfile entry '{norm}' in {path}")
    if len(parts_folded) >= 2 and parts_folded[1] == "node_modules":
        fail(f"Disallowed bundled node_modules entry '{norm}' in {path}")
    return norm


def validate_package_json_policy(raw_bytes, path):
    try:
        pkg = json.loads(raw_bytes.decode("utf-8", "strict"))
    except Exception as exc:
        fail(f"Invalid package/package.json JSON in {path}: {exc}")
    if not isinstance(pkg, dict):
        fail(f"Expected JSON object in package/package.json of {path}")
    if pkg.get("gypfile"):
        fail(f"Disallowed gypfile setting in package/package.json of {path}")
    for key in ("bundleDependencies", "bundledDependencies"):
        val = pkg.get(key)
        if val is not None and val is not False and val != []:
            fail(f"Disallowed non-empty {key} in package/package.json of {path}")


def decompress_single_gzip(tgz_path):
    with open(tgz_path, "rb") as f:
        raw_gz = f.read()
    if not raw_gz:
        fail(f"Empty tarball: {tgz_path}")
    d = zlib.decompressobj(16 + zlib.MAX_WBITS)
    try:
        raw_tar = d.decompress(raw_gz, MAX_TAR_BYTES + 1)
        if d.unconsumed_tail or len(raw_tar) > MAX_TAR_BYTES:
            fail(f"Tarball exceeds maximum uncompressed size ({MAX_TAR_BYTES} bytes): {tgz_path}")
        raw_tar += d.flush()
    except zlib.error as exc:
        fail(f"Corrupt gzip stream in {tgz_path}: {exc}")
    if not d.eof:
        fail(f"Truncated gzip stream in {tgz_path}")
    if d.unused_data != b"":
        fail(f"Multi-member gzip or trailing bytes ({len(d.unused_data)} bytes) in {tgz_path}")
    if len(raw_tar) < 1024 or (len(raw_tar) % 512) != 0:
        fail(f"Invalid tar stream length ({len(raw_tar)}) in {tgz_path}")
    return raw_tar


def parse_and_validate(tgz_path, strict_canonical=False):
    raw_tar = decompress_single_gzip(tgz_path)
    n = len(raw_tar)
    offset = 0
    saw_eof = False
    pending_pax = None
    pending_longname = None
    seen_folded = {}
    dir_folded = {}
    dirs = set()
    files = {}

    while offset < n:
        block = raw_tar[offset : offset + 512]
        if block == ZERO_BLOCK:
            if pending_pax is not None or pending_longname is not None:
                fail(f"Dangling extended tar header before EOF in {tgz_path}")
            rem = raw_tar[offset:]
            if rem != b"\x00" * len(rem):
                fail(f"Non-zero data after tar EOF zero block in {tgz_path}")
            if strict_canonical:
                if len(rem) != 1024:
                    fail(f"Canonical tar must end with exact 2 zero blocks (got {len(rem)} bytes) in {tgz_path}")
            else:
                if len(rem) < 1024:
                    fail(f"Truncated tar EOF trailer ({len(rem)} bytes) in {tgz_path}")
            saw_eof = True
            break

        verify_checksum(block, tgz_path, strict_canonical=strict_canonical)
        header_size = parse_octal(block[124:136], "size", tgz_path)
        mode = parse_octal(block[100:108], "mode", tgz_path)
        typeflag = block[156:157]
        magic = block[257:263]
        version = block[263:265]
        offset += 512

        if strict_canonical:
            if magic != b"ustar\x00":
                fail(f"Disallowed canonical tar magic {magic!r} in {tgz_path}")
            if version != b"00":
                fail(f"Disallowed canonical tar version {version!r} in {tgz_path}")

        if typeflag == b"x":
            if strict_canonical:
                fail(f"PAX header disallowed in canonical tar {tgz_path}")
            if pending_pax is not None or pending_longname is not None:
                fail(f"Conflicting/consecutive extended tar headers in {tgz_path}")
            padded = ((header_size + 511) // 512) * 512
            if offset + padded > n:
                fail(f"Truncated PAX header data in {tgz_path}")
            data = raw_tar[offset : offset + header_size]
            if raw_tar[offset + header_size : offset + padded] != b"\x00" * (padded - header_size):
                fail(f"Non-zero tar block padding in PAX header of {tgz_path}")
            offset += padded
            pending_pax = parse_pax(data, tgz_path)
            continue

        if typeflag == b"L":
            if strict_canonical:
                fail(f"GNU longname header disallowed in canonical tar {tgz_path}")
            if pending_pax is not None or pending_longname is not None:
                fail(f"Conflicting/consecutive extended tar headers in {tgz_path}")
            padded = ((header_size + 511) // 512) * 512
            if offset + padded > n:
                fail(f"Truncated GNU longname data in {tgz_path}")
            data = raw_tar[offset : offset + header_size]
            if raw_tar[offset + header_size : offset + padded] != b"\x00" * (padded - header_size):
                fail(f"Non-zero tar block padding in GNU longname of {tgz_path}")
            offset += padded
            if data.endswith(b"\x00"):
                data = data[:-1]
            if b"\x00" in data:
                fail(f"Embedded NUL in GNU longname of {tgz_path}")
            try:
                pending_longname = data.decode("utf-8", "strict")
            except UnicodeDecodeError:
                fail(f"Non-UTF-8 GNU longname in {tgz_path}")
            continue

        if strict_canonical:
            if typeflag not in (b"0", b"5"):
                fail(f"Disallowed canonical tar typeflag {typeflag!r} in {tgz_path}")
        else:
            if typeflag not in (b"0", b"\x00", b"5"):
                fail(f"Disallowed tar typeflag {typeflag!r} in {tgz_path}")

        is_dir = typeflag == b"5"
        member_size = header_size
        if pending_pax is not None and "size" in pending_pax:
            s_val = pending_pax["size"]
            if not s_val.isdigit():
                fail(f"Invalid PAX size '{s_val}' in {tgz_path}")
            pax_size = int(s_val)
            if header_size != 0 and header_size != pax_size:
                fail(f"Conflicting tar header size ({header_size}) vs PAX size ({pax_size}) in {tgz_path}")
            member_size = pax_size

        if is_dir and member_size != 0:
            fail(f"Directory entry has non-zero size ({member_size}) in {tgz_path}")

        if any(block[157:257]):
            fail(f"Non-empty tar linkname field in {tgz_path}")
        name_head, _, name_tail = block[0:100].partition(b"\x00")
        if any(name_tail):
            fail(f"Non-NUL bytes after NUL in tar name field of {tgz_path}")
        prefix_raw = block[345:500] if (magic == b"ustar\x00" and version == b"00") else b""
        prefix_head, _, prefix_tail = prefix_raw.partition(b"\x00")
        if any(prefix_tail):
            fail(f"Non-NUL bytes after NUL in tar prefix field of {tgz_path}")
        if pending_pax is not None and "path" in pending_pax:
            raw_path = pending_pax["path"]
        elif pending_longname is not None:
            raw_path = pending_longname
        else:
            try:
                name_s = name_head.decode("utf-8", "strict")
                prefix_s = prefix_head.decode("utf-8", "strict")
            except UnicodeDecodeError:
                fail(f"Non-UTF-8 tar path in {tgz_path}")
            raw_path = f"{prefix_s}/{name_s}" if prefix_s else name_s

        pending_pax = None
        pending_longname = None

        padded = ((member_size + 511) // 512) * 512
        if offset + padded > n:
            fail(f"Truncated tar member data for '{raw_path}' in {tgz_path}")
        data = raw_tar[offset : offset + member_size]
        if raw_tar[offset + member_size : offset + padded] != b"\x00" * (padded - member_size):
            fail(f"Non-zero tar block padding for '{raw_path}' in {tgz_path}")
        offset += padded

        norm = validate_path(raw_path, is_dir, tgz_path)
        folded = fold(norm)
        if folded in seen_folded:
            fail(f"Duplicate or case/NFD-colliding tar entry in {tgz_path}: '{norm}' collides with '{seen_folded[folded][1]}'")
        seen_folded[folded] = (is_dir, norm)
        if is_dir:
            dirs.add(norm)
            dir_folded[folded] = norm
        else:
            files[norm] = (0o755 if (mode & 0o111) else 0o644, data)

    if not saw_eof:
        fail(f"Missing tar EOF zero blocks in {tgz_path}")

    # Validate ancestor hierarchy and case/NFD consistency of all implicit parent directories.
    all_dirs = set(dirs)
    for is_dir, norm in seen_folded.values():
        parts = norm.split("/")
        for i in range(1, len(parts)):
            anc = "/".join(parts[:i])
            anc_f = fold(anc)
            if anc_f in seen_folded and not seen_folded[anc_f][0]:
                fail(f"Tar entry '{norm}' is nested under regular file '{seen_folded[anc_f][1]}' in {tgz_path}")
            if anc_f in dir_folded and dir_folded[anc_f] != anc:
                fail(f"Case/NFD-colliding parent directory '{anc}' vs '{dir_folded[anc_f]}' in {tgz_path}")
            dir_folded[anc_f] = anc
            all_dirs.add(anc)

    if "package/package.json" not in files:
        fail(f"Expected exactly 1 regular package/package.json in {tgz_path}")
    validate_package_json_policy(files["package/package.json"][1], tgz_path)

    if strict_canonical:
        expected_tar = build_canonical_tar(tgz_path, all_dirs, files)
        if raw_tar != expected_tar:
            fail(f"Tar stream is not byte-identical to canonical USTAR output in {tgz_path}")

    return all_dirs, files


def build_canonical_tar(tgz_path, all_dirs, files):
    entries = []
    for d in all_dirs:
        entries.append((d, True, 0o755, b""))
    for p, (mode, data) in files.items():
        entries.append((p, False, mode, data))
    entries.sort(key=lambda item: item[0])

    tar_buf = io.BytesIO()
    for norm, is_dir, mode, data in entries:
        ti = tarfile.TarInfo(name=norm)
        ti.type = tarfile.DIRTYPE if is_dir else tarfile.REGTYPE
        ti.mode = mode
        ti.size = 0 if is_dir else len(data)
        ti.mtime = 0
        ti.uid = 0
        ti.gid = 0
        ti.uname = ""
        ti.gname = ""
        try:
            hdr = ti.tobuf(format=tarfile.USTAR_FORMAT)
        except Exception as exc:
            fail(f"Entry '{norm}' cannot be represented in strict USTAR format for {tgz_path}: {exc}")
        tar_buf.write(hdr)
        if not is_dir and data:
            tar_buf.write(data)
            rem = len(data) % 512
            if rem:
                tar_buf.write(b"\x00" * (512 - rem))
    tar_buf.write(b"\x00" * 1024)
    return tar_buf.getvalue()


def write_canonical(tgz_path, all_dirs, files):
    tar_bytes = build_canonical_tar(tgz_path, all_dirs, files)
    parent = os.path.dirname(os.path.abspath(tgz_path))
    fd, tmp_path = tempfile.mkstemp(prefix=".canon-", suffix=".tgz", dir=parent)
    try:
        with os.fdopen(fd, "wb") as raw_f:
            with gzip.GzipFile(filename="", mode="wb", fileobj=raw_f, mtime=0, compresslevel=9) as gz:
                gz.write(tar_bytes)
        os.replace(tmp_path, tgz_path)
    except Exception:
        if os.path.exists(tmp_path):
            os.unlink(tmp_path)
        raise


if sys.argv[1] == "--print-package-json":
    if len(sys.argv) != 3 or not os.path.isfile(sys.argv[2]):
        fail("Usage: canonicalize-npm.sh --print-package-json <tgz>")
    _, files = parse_and_validate(sys.argv[2], strict_canonical=True)
    sys.stdout.buffer.write(files["package/package.json"][1])
    sys.exit(0)

targets = []
for arg in sys.argv[1:]:
    if arg.startswith("--"):
        fail(f"Unknown option: {arg}")
    if os.path.isdir(arg):
        targets.extend(sorted(glob.glob(os.path.join(arg, "*.tgz"))))
    elif os.path.isfile(arg):
        targets.append(arg)
    else:
        fail(f"Missing npm tarball path: {arg}")

if not targets:
    fail("No .tgz files found to canonicalize")

for tgz in targets:
    all_dirs, files = parse_and_validate(tgz, strict_canonical=False)
    write_canonical(tgz, all_dirs, files)
    parse_and_validate(tgz, strict_canonical=True)

print(f"ok - canonicalized and verified {len(targets)} npm tarball(s)")
PY
