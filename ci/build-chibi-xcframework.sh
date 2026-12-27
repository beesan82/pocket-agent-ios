#!/usr/bin/env bash
# Build the pinned chibi C ABI for iOS device and simulator (ADR-058).
set -euo pipefail

CHIBI_REPO="https://github.com/simulacra-inc/chibi-runtime"
CHIBI_COMMIT="2f92f5b1e471a8f871525d7263858e7fcabace5b"
CHIBI_SHIM_SHA256="05b7c2d533056d724eb29b5ff731174364525d138cb9d38ba797fedd1ccda28d"
RUST_VERSION="1.90.0"
RUSTUP_VERSION="1.28.2"
IPHONEOS_DEPLOYMENT_TARGET="27.0"
DEVICE_TARGET="aarch64-apple-ios"
SIM_TARGET="aarch64-apple-ios-sim"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SHIM="$ROOT/VendorSrc/chibi-ffi"
VENDOR="$ROOT/Vendor"
OUT="$VENDOR/chibi.xcframework"
STAMP="$VENDOR/.chibi-xcframework-version"
SCRATCH="$ROOT/.chibi-build"

fail() {
  echo "error: $*" >&2
  exit 1
}

shim_sha256() {
  python3 - "$SHIM" <<'PY'
import hashlib
import os
from pathlib import Path
import sys

root = Path(sys.argv[1])

def files(path):
    if path.is_symlink():
        sys.exit(f"error: symlink in shim: {path.relative_to(root)}")
    if path.is_dir():
        for child in path.iterdir():
            yield from files(child)
    elif path.is_file():
        yield path
    else:
        sys.exit(f"error: missing or irregular shim input: {path.relative_to(root)}")

if root.is_symlink() or not root.is_dir():
    sys.exit("error: expected shim directory")
paths = []
for name in ("Cargo.toml", "Cargo.lock", "src", "include"):
    path = root / name
    if not (path.is_dir() if name in ("src", "include") else path.is_file()):
        sys.exit(f"error: missing shim input: {name}")
    paths.extend(files(path))

digest = hashlib.sha256()
for path in sorted(paths, key=lambda path: os.fsencode(path.relative_to(root))):
    digest.update(os.fsencode(path.relative_to(root)) + b"\0")
    digest.update(hashlib.sha256(path.read_bytes()).hexdigest().encode("ascii") + b"\n")
print(digest.hexdigest())
PY
}

if [[ "$#" -eq 1 && "$1" == "--print-shim-sha256" ]]; then
  shim_sha256
  exit 0
fi
[[ "$#" -eq 0 ]] || fail "usage: bash ci/build-chibi-xcframework.sh [--print-shim-sha256]"
ACTUAL_SHIM="$(shim_sha256)"
[[ "$ACTUAL_SHIM" == "$CHIBI_SHIM_SHA256" ]] ||
  fail "update CHIBI_SHIM_SHA256 to $(bash "$ROOT/ci/build-chibi-xcframework.sh" --print-shim-sha256)"
[[ "$(uname -s)" == Darwin ]] || fail "macOS with Xcode is required"

XCODE_VERSION="$(xcodebuild -version)"
XCODE_BUILD="$(awk '/^Build version / {print $3}' <<< "$XCODE_VERSION")"
DEVICE_SDK_BUILD="$(xcrun --sdk iphoneos --show-sdk-build-version)"
SIM_SDK_BUILD="$(xcrun --sdk iphonesimulator --show-sdk-build-version)"
[[ -n "$XCODE_BUILD" && -n "$DEVICE_SDK_BUILD" && -n "$SIM_SDK_BUILD" ]] ||
  fail "could not determine Xcode and SDK build versions"
SCRIPT_HASH="$(shasum -a 256 < "${BASH_SOURCE[0]}")"
SCRIPT_HASH="${SCRIPT_HASH%% *}"

validate_framework() {
  python3 - "$1" <<'PY'
from pathlib import Path
import plistlib
import sys

root = Path(sys.argv[1])
try:
    with (root / "Info.plist").open("rb") as plist:
        libraries = plistlib.load(plist)["AvailableLibraries"]
    if len(libraries) != 2:
        raise ValueError("expected two slices")
    slices = {}
    identifiers = set()
    for library in libraries:
        variant = library.get("SupportedPlatformVariant", "device")
        if (library["SupportedPlatform"] != "ios"
                or library["SupportedArchitectures"] != ["arm64"]
                or variant not in ("device", "simulator") or variant in slices):
            raise ValueError("expected iOS arm64 device and simulator slices")
        identifier = library["LibraryIdentifier"]
        if not identifier or Path(identifier).name != identifier or identifier in (".", "..") or identifier in identifiers:
            raise ValueError("invalid library identifier")
        identifiers.add(identifier)
        if library["LibraryPath"] != "libchibi.a" or library["HeadersPath"] != "Headers":
            raise ValueError("unexpected slice paths")
        directory = root / identifier
        if (directory / "Headers" / "module.modulemap").exists():
            raise ValueError(f"module.modulemap at the {variant} Headers root")
        for path in ("libchibi.a", "Headers/chibi/chibi_c.h", "Headers/chibi/module.modulemap"):
            if not (directory / path).is_file():
                raise ValueError(f"missing {variant} {path}")
        slices[variant] = identifier
    print(slices["device"])
    print(slices["simulator"])
except (OSError, KeyError, TypeError, ValueError, plistlib.InvalidFileException) as error:
    sys.exit(f"error: invalid chibi.xcframework: {error}")
PY
}

vault_check() {
  python3 - "$1" <<'PY'
from pathlib import Path
import re
import sys

root = Path(sys.argv[1])
network = re.compile(
    r"\b(?:std|tokio)\s*::\s*net\b|"
    r"TcpStream|TcpListener|UdpSocket|ToSocketAddrs|"
    r"\b(?:reqwest|hyper|ureq|socket2|curl|libcurl|CFNetwork|CFSocket|NWConnection)\b|"
    r"\b(?:socket|connect|getaddrinfo)\s*\("
)
allowed_lines = set()
paths = [root / "Cargo.toml"]
for name in ("core", "tts", "yomi", "chibi-ffi"):
    crate = root / "crates" / name
    paths.append(crate / "Cargo.toml")
    build = crate / "build.rs"
    if build.exists() or build.is_symlink():
        paths.append(build)
    src = crate / "src"
    if not src.is_dir() or src.is_symlink():
        sys.exit(f"error: missing or symlinked source directory: {src.relative_to(root)}")

    def walk_error(error):
        raise error

    import os
    rust_files = []
    for directory, dirs, files in os.walk(src, onerror=walk_error):
        for child in dirs:
            if (Path(directory) / child).is_symlink():
                sys.exit("error: symlinked Rust source directory")
        rust_files.extend(Path(directory) / file for file in files if file.endswith(".rs"))
    if not rust_files:
        sys.exit(f"error: no Rust files in {src.relative_to(root)}")
    paths.extend(rust_files)

hits = False
for path in paths:
    relative = str(path.relative_to(root))
    if path.is_symlink() or not path.is_file():
        sys.exit(f"error: missing or irregular source input: {relative}")
    source = path.read_text(encoding="utf-8")
    for match in network.finditer(source):
        start = source.rfind("\n", 0, match.start()) + 1
        end = source.find("\n", match.end())
        line = source[start:end if end >= 0 else len(source)]
        if "\n" in line or (relative, line) not in allowed_lines:
            print(f"error: networking API in {relative}:{source.count(chr(10), 0, start) + 1}",
                  file=sys.stderr)
            hits = True
if hits:
    sys.exit(1)
PY
}

mkdir -p "$SCRATCH" "$VENDOR"
WORK="$(mktemp -d "$SCRATCH/build.XXXXXX")"
LOCK="$SCRATCH/publish.lock"
LOCK_HELD=0
PUBLISHING=0
STAGE=""
cleanup() {
  local status=$?
  local preserve_stage=0
  trap - EXIT
  trap '' HUP INT TERM
  if [[ "$PUBLISHING" == 1 ]]; then
    if [[ ! -e "$STAGE/version" ]]; then
      rm -f "$STAMP" || preserve_stage=1
    fi
    if [[ ! -e "$STAGE/chibi.xcframework" ]]; then
      rm -rf "$OUT" || preserve_stage=1
    fi
    if [[ -e "$STAGE/previous-framework" || -L "$STAGE/previous-framework" ]]; then
      mv "$STAGE/previous-framework" "$OUT" || preserve_stage=1
    fi
    if [[ "$preserve_stage" == 0 && ( -e "$STAGE/previous-version" || -L "$STAGE/previous-version" ) ]]; then
      mv "$STAGE/previous-version" "$STAMP" || preserve_stage=1
    fi
  fi
  if [[ "$LOCK_HELD" == 1 ]]; then
    rm -f "$LOCK/pid"
    rmdir "$LOCK"
  fi
  if [[ "$preserve_stage" == 1 ]]; then
    echo "error: restore failed, recovery files at $STAGE" >&2
    status=1
  elif [[ -n "$STAGE" ]]; then
    rm -rf "$STAGE"
  fi
  rm -rf "$WORK"
  exit "$status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

write_stamp() {
  printf '%s\n' 'format=1' "upstream=$CHIBI_COMMIT" "shim=$CHIBI_SHIM_SHA256" \
    "script=$SCRIPT_HASH" "rust=$RUST_VERSION" "ios_min=$IPHONEOS_DEPLOYMENT_TARGET" \
    "targets=$DEVICE_TARGET,$SIM_TARGET" "xcode=$XCODE_BUILD" \
    "iphoneos=$DEVICE_SDK_BUILD" "iphonesimulator=$SIM_SDK_BUILD"
}
write_stamp > "$WORK/version"
cache_matches() {
  [[ -f "$STAMP" ]] && cmp -s "$WORK/version" "$STAMP" &&
    validate_framework "$OUT" >/dev/null
}
if [[ ! -d "$LOCK" ]] && cache_matches && [[ ! -d "$LOCK" ]]; then
  echo "chibi.xcframework $CHIBI_COMMIT already present"
  exit 0
fi

SRC="$WORK/chibi-runtime"
mkdir "$SRC"
git -C "$SRC" init -q
git -C "$SRC" remote add origin "$CHIBI_REPO"
git -C "$SRC" fetch --depth 1 origin "$CHIBI_COMMIT"
git -C "$SRC" checkout -q --detach FETCH_HEAD
[[ "$(git -C "$SRC" rev-parse HEAD)" == "$CHIBI_COMMIT" ]] || fail "unexpected upstream commit"
[[ ! -e "$SRC/crates/chibi-ffi" && ! -L "$SRC/crates/chibi-ffi" ]] ||
  fail "upstream already contains crates/chibi-ffi"
mkdir "$SRC/crates/chibi-ffi"
cp -R "$SHIM/Cargo.toml" "$SHIM/src" "$SHIM/include" "$SRC/crates/chibi-ffi/"
cp "$SHIM/Cargo.lock" "$SRC/Cargo.lock"
# Recheck the actual copied inputs before building, including the lock.
(
  SHIM="$SRC/crates/chibi-ffi"
  ln "$SRC/Cargo.lock" "$SHIM/Cargo.lock"
  [[ "$(shim_sha256)" == "$CHIBI_SHIM_SHA256" ]] || fail "copied shim digest changed"
  rm "$SHIM/Cargo.lock"
)
vault_check "$SRC"

CARGO_BIN_DIR="${CARGO_HOME:-$HOME/.cargo}/bin"
if command -v rustup >/dev/null 2>&1; then
  RUSTUP="$(command -v rustup)"
elif [[ -x "$CARGO_BIN_DIR/rustup" ]]; then
  RUSTUP="$CARGO_BIN_DIR/rustup"
elif [[ -x "$HOME/.cargo/bin/rustup" ]]; then
  RUSTUP="$HOME/.cargo/bin/rustup"
else
  case "$(uname -m)" in
    arm64) host=aarch64-apple-darwin ;;
    x86_64) host=x86_64-apple-darwin ;;
    *) fail "unsupported macOS host architecture" ;;
  esac
  url="https://static.rust-lang.org/rustup/archive/$RUSTUP_VERSION/$host/rustup-init"
  curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
    --output "$WORK/rustup-init" "$url"
  curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
    --output "$WORK/rustup-init.sha256" "$url.sha256"
  read -r expected_hash _ < "$WORK/rustup-init.sha256"
  actual_hash="$(shasum -a 256 < "$WORK/rustup-init")"
  [[ "$expected_hash" =~ ^[0-9a-f]{64}$ && "${actual_hash%% *}" == "$expected_hash" ]] ||
    fail "rustup-init checksum mismatch"
  chmod +x "$WORK/rustup-init"
  "$WORK/rustup-init" -y --profile minimal --default-toolchain none --no-modify-path
  RUSTUP="$CARGO_BIN_DIR/rustup"
fi
"$RUSTUP" toolchain install "$RUST_VERSION" --profile minimal
"$RUSTUP" target add --toolchain "$RUST_VERSION" "$DEVICE_TARGET" "$SIM_TARGET"
# Use the proxy alongside rustup to avoid selecting a standalone cargo on PATH.
CARGO="$(dirname "$RUSTUP")/cargo"

export CARGO_TARGET_DIR="$WORK/target"
export CARGO_PROFILE_RELEASE_PANIC=unwind
export IPHONEOS_DEPLOYMENT_TARGET

check_dependencies() {
  local target="$1"
  local tree="$WORK/tree-$target"
  "$CARGO" "+$RUST_VERSION" tree --locked -p chibi-ffi --target "$target" \
    -e normal,build --prefix none --format '{p}' > "$tree"
  python3 - "$tree" <<'PY'
from pathlib import Path
import re
import sys

names = re.compile(r"(?:reqwest|hyper|ureq|socket2|curl|libcurl|CFNetwork|CFSocket|NWConnection)(?:[-_].*)?", re.I)
for line in Path(sys.argv[1]).read_text().splitlines():
    fields = line.split()
    if fields and names.fullmatch(fields[0]):
        sys.exit(f"error: networking dependency: {fields[0]}")
PY
}

build_slice() {
  local sdk="$1" target="$2" sdkroot
  sdkroot="$(xcrun --sdk "$sdk" --show-sdk-path)"
  SDKROOT="$sdkroot" "$CARGO" "+$RUST_VERSION" build --locked --release -p chibi-ffi --target "$target"
}
(
  cd "$SRC"
  check_dependencies "$DEVICE_TARGET"
  check_dependencies "$SIM_TARGET"
  build_slice iphoneos "$DEVICE_TARGET"
  build_slice iphonesimulator "$SIM_TARGET"
)

# Stage beside the final framework so publication uses same-filesystem renames.
STAGE="$(mktemp -d "$VENDOR/.chibi-stage.XXXXXX")"
# Xcode copies the headers of static-library XCFrameworks into one shared include/ directory.
# dmeng.xcframework already puts its module.modulemap at the Headers root, so chibi's goes one
# level down (Headers/chibi/), where `import chibi` still finds it.
HEADERS="$WORK/headers"
mkdir -p "$HEADERS/chibi"
cp "$SRC/crates/chibi-ffi/include/chibi_c.h" "$SRC/crates/chibi-ffi/include/module.modulemap" "$HEADERS/chibi/"
xcodebuild -create-xcframework \
  -library "$CARGO_TARGET_DIR/$DEVICE_TARGET/release/libchibi.a" -headers "$HEADERS" \
  -library "$CARGO_TARGET_DIR/$SIM_TARGET/release/libchibi.a" -headers "$HEADERS" \
  -output "$STAGE/chibi.xcframework"
SLICES="$(validate_framework "$STAGE/chibi.xcframework")"

verify_slice() {
  local sdk="$1" target="$2" identifier="$3" symbol
  local slice="$STAGE/chibi.xcframework/$identifier"
  xcrun --sdk "$sdk" nm -gUj "$slice/libchibi.a" > "$WORK/symbols-$sdk"
  for symbol in chibi_yomi_create chibi_yomi_free chibi_yomi_read_layer1 \
    chibi_tts_create chibi_tts_free chibi_tts_metadata chibi_tts_synthesize \
    chibi_samples_free chibi_string_free; do
    grep -Fxq "_$symbol" "$WORK/symbols-$sdk" || fail "$sdk missing symbol $symbol"
  done
  xcrun --sdk "$sdk" clang -target "$target" -isysroot "$(xcrun --sdk "$sdk" --show-sdk-path)" \
    -I "$slice/Headers" -fmodules "-fmodules-cache-path=$WORK/modules" \
    -fsyntax-only "$WORK/import.m"
}
printf '%s\n' '@import chibi;' > "$WORK/import.m"
verify_slice iphoneos "arm64-apple-ios$IPHONEOS_DEPLOYMENT_TARGET" "${SLICES%%$'\n'*}"
verify_slice iphonesimulator "arm64-apple-ios$IPHONEOS_DEPLOYMENT_TARGET-simulator" "${SLICES#*$'\n'}"
cp "$WORK/version" "$STAGE/version"

# Serialize publication. A lock left by SIGKILL requires manual removal once
# the recorded owner has exited.
for ((attempt = 0; attempt < 60; attempt++)); do
  if mkdir "$LOCK" 2>/dev/null; then
    LOCK_HELD=1
    break
  fi
  sleep 1
done
[[ "$LOCK_HELD" == 1 ]] || fail "publication lock busy: $LOCK"
printf '%s\n' "$$" > "$LOCK/pid"
if cache_matches; then
  echo "chibi.xcframework $CHIBI_COMMIT already present"
  exit 0
fi
PUBLISHING=1
if [[ -e "$STAMP" || -L "$STAMP" ]]; then
  mv "$STAMP" "$STAGE/previous-version"
fi
if [[ -e "$OUT" || -L "$OUT" ]]; then
  mv "$OUT" "$STAGE/previous-framework"
fi
mv "$STAGE/chibi.xcframework" "$OUT"
mv "$STAGE/version" "$STAMP"
PUBLISHING=0
echo "chibi.xcframework $CHIBI_COMMIT built at $OUT"
