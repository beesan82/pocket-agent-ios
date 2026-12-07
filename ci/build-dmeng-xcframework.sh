#!/usr/bin/env bash
# Builds dmeng.xcframework (iOS device + simulator slices) from a pinned prefetchable-store commit and
# places it at Vendor/dmeng.xcframework (ADR-055: big-mode engine, design doc chapter 1).
# Idempotent: when the framework for this commit is already there (e.g. restored from the CI or
# Codemagic cache), it exits without rebuilding.
set -euo pipefail

# Upstream has no tags; the pin is the main HEAD that spike S3 read (2026-12-05).
DMENG_REPO="https://github.com/jalenluorion/prefetchable-store"
DMENG_COMMIT="c391baa73a53d4b26df27a213e616c9d029dcf3d"

# Must match project.yml (deploymentTarget iOS).
IOS_DEPLOYMENT_TARGET="27.0"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$ROOT/Vendor/dmeng.xcframework"
STAMP="$ROOT/Vendor/.dmeng-xcframework-version"
SCRATCH="$ROOT/.dmeng-build"
SRC="$SCRATCH/prefetchable-store"

if [[ -d "$OUT" && -f "$STAMP" && "$(cat "$STAMP")" == "$DMENG_COMMIT" ]]; then
  echo "dmeng.xcframework $DMENG_COMMIT already present"
  exit 0
fi

if ! command -v cmake >/dev/null 2>&1; then
  brew install cmake
fi

rm -rf "$SCRATCH"
mkdir -p "$SRC"

# A commit SHA cannot be passed to `git clone --branch`, so fetch the single commit instead.
git -C "$SRC" init -q
git -C "$SRC" remote add origin "$DMENG_REPO"
git -C "$SRC" fetch --depth 1 origin "$DMENG_COMMIT"
git -C "$SRC" checkout -q FETCH_HEAD

# Vault check (design doc chapter 8): the engine must not talk to the network. Fail if the upstream
# sources call any networking API, so every pin bump is checked mechanically.
for dir in src bindings include; do
  if [[ ! -d "$SRC/$dir" ]]; then
    echo "error: expected upstream directory '$dir' is missing" >&2
    exit 1
  fi
done
NETWORK_PATTERN='URLSession|NSURLConnection|NSURLRequest|CFNetwork|CFStream|CFSocket|NWConnection|nw_connection|Network/Network\.h|import Network|curl_|curl/curl\.h|libcurl|sys/socket\.h|netdb\.h|arpa/inet\.h|netinet/|(^|[^_[:alnum:]])socket\(|getaddrinfo|gethostbyname'
set +e
NETWORK_HITS="$(cd "$SRC" && grep -rnE \
  --include='*.c' --include='*.cc' --include='*.cpp' --include='*.cxx' \
  --include='*.h' --include='*.hh' --include='*.hpp' \
  --include='*.m' --include='*.mm' --include='*.swift' \
  "$NETWORK_PATTERN" src bindings include)"
GREP_STATUS=$?
set -e
if [[ $GREP_STATUS -eq 0 ]]; then
  echo "error: networking API found in upstream sources at $DMENG_COMMIT:" >&2
  echo "$NETWORK_HITS" >&2
  exit 1
elif [[ $GREP_STATUS -ne 1 ]]; then
  echo "error: networking API check failed (grep exit $GREP_STATUS)" >&2
  exit 1
fi
echo "No networking API in upstream src/ bindings/ include/"

HEADERS="$SCRATCH/headers"
mkdir -p "$HEADERS"
cp "$SRC/bindings/c/public/dmeng_c.h" "$HEADERS/"
cat > "$HEADERS/module.modulemap" <<'EOF'
module dmeng {
  header "dmeng_c.h"
  export *
}
EOF

# Configures and builds only the C API target (dmeng_c) for one SDK, then merges the four static
# libraries (msfmt, dmengcore, dmengserve, dmeng_c) into one libdmeng.a for that slice.
# DM_ARCH is left at the upstream default.
build_slice() {
  local sdk="$1"
  shift
  local build="$SCRATCH/build-$sdk"
  cmake -S "$SRC" -B "$build" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_SYSTEM_NAME=iOS \
    -DCMAKE_OSX_SYSROOT="$sdk" \
    -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET="$IOS_DEPLOYMENT_TARGET" \
    "$@"
  cmake --build "$build" --config Release --target dmeng_c --parallel

  local libs=()
  local name found
  for name in msfmt dmengcore dmengserve dmeng_c; do
    found="$(find "$build" -name "lib$name.a" -type f)"
    if [[ -z "$found" || "$(echo "$found" | wc -l | tr -d ' ')" != "1" ]]; then
      echo "error: expected exactly one lib$name.a for $sdk, found: ${found:-none}" >&2
      exit 1
    fi
    libs+=("$found")
  done
  mkdir -p "$SCRATCH/out-$sdk"
  libtool -static -o "$SCRATCH/out-$sdk/libdmeng.a" "${libs[@]}"
}

# Device: Metal on explicitly. Simulator: upstream default (DM_METAL is ON on APPLE); the slice exists
# only for compiling and linking, big mode does not run on the simulator.
build_slice iphoneos -DDM_METAL=ON
build_slice iphonesimulator

mkdir -p "$ROOT/Vendor"
rm -rf "$OUT"
xcodebuild -create-xcframework \
  -library "$SCRATCH/out-iphoneos/libdmeng.a" -headers "$HEADERS" \
  -library "$SCRATCH/out-iphonesimulator/libdmeng.a" -headers "$HEADERS" \
  -output "$OUT"
echo "$DMENG_COMMIT" > "$STAMP"

rm -rf "$SCRATCH"
echo "dmeng.xcframework $DMENG_COMMIT built at $OUT"
