#!/usr/bin/env bash
#
# build-freerdp-ios.sh — builds GreyLink's embedded RDP engine.
#
# Produces Vendor/FreeRDP.xcframework (FreeRDP 3.x + OpenSSL 3.x, static, with headers)
# for iPhone/iPad devices (arm64) and the iOS Simulator (arm64, optionally x86_64).
#
# Requirements (macOS): Xcode + command line tools, CMake ≥ 3.20, git, perl, curl.
#                       Ninja is used if installed (brew install cmake ninja).
#
# Usage:   Scripts/build-freerdp-ios.sh
# Options (environment variables):
#   FREERDP_VERSION=3.30.0       FreeRDP git tag
#   OPENSSL_VERSION=3.5.0        OpenSSL release
#   IOS_MIN=17.0                 Minimum iOS version (match the app's deployment target)
#   SIMULATOR_X86_64=1           Also build the Intel simulator slice (0 to skip)
#   JOBS=<n>                     Parallel build jobs
#
# After it finishes: in Xcode, select the GreyLink target › General ›
# "Frameworks, Libraries, and Embedded Content", click +, "Add Other… › Add Files…",
# pick Vendor/FreeRDP.xcframework and choose "Do Not Embed". Build. Settings ›
# Remote Desktop then shows "Built-in RDP engine: FreeRDP <version>".
#
set -euo pipefail

FREERDP_VERSION="${FREERDP_VERSION:-3.30.0}"
OPENSSL_VERSION="${OPENSSL_VERSION:-3.5.0}"
IOS_MIN="${IOS_MIN:-17.0}"
SIMULATOR_X86_64="${SIMULATOR_X86_64:-1}"
JOBS="${JOBS:-$(sysctl -n hw.ncpu 2>/dev/null || echo 8)}"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$ROOT/.build-freerdp"
OUT="$ROOT/Vendor"
SRC="$WORK/src"
mkdir -p "$WORK" "$SRC" "$OUT"

log() { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
die() { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }

[[ "$(uname)" == "Darwin" ]] || die "This script must run on macOS with Xcode installed."
command -v xcrun >/dev/null || die "Xcode command line tools not found (xcode-select --install)."
command -v cmake >/dev/null || die "CMake not found (brew install cmake)."
GENERATOR="Unix Makefiles"
command -v ninja >/dev/null && GENERATOR="Ninja"

# ----------------------------------------------------------------------------- sources
if [[ ! -d "$SRC/openssl-$OPENSSL_VERSION" ]]; then
  log "Downloading OpenSSL $OPENSSL_VERSION"
  curl -fL "https://github.com/openssl/openssl/releases/download/openssl-$OPENSSL_VERSION/openssl-$OPENSSL_VERSION.tar.gz" \
    -o "$SRC/openssl.tar.gz"
  tar -xzf "$SRC/openssl.tar.gz" -C "$SRC"
fi
if [[ ! -d "$SRC/FreeRDP-$FREERDP_VERSION" ]]; then
  log "Downloading FreeRDP $FREERDP_VERSION"
  git clone --depth 1 --branch "$FREERDP_VERSION" https://github.com/FreeRDP/FreeRDP.git "$SRC/FreeRDP-$FREERDP_VERSION"
fi

# ----------------------------------------------------------------------------- OpenSSL
build_openssl() {   # $1 = slice name, $2 = OpenSSL target, $3 = min-version flag
  local slice="$1" target="$2" minflag="$3"
  local prefix="$WORK/$slice/openssl"
  [[ -f "$prefix/lib/libcrypto.a" ]] && return
  log "OpenSSL → $slice ($target)"
  local build="$WORK/$slice/openssl-build"
  mkdir -p "$WORK/$slice"
  rm -rf "$build"; cp -R "$SRC/openssl-$OPENSSL_VERSION" "$build"
  ( cd "$build"
    ./Configure "$target" no-shared no-tests no-apps no-docs no-ui-console no-engine no-async \
      "$minflag" --prefix="$prefix" --openssldir="$prefix/ssl" >/dev/null
    make -j"$JOBS" build_libs >/dev/null
    make install_dev >/dev/null )
}

# ----------------------------------------------------------------------------- FreeRDP
# The option set below was verified to configure, build and connect with GreyLink's
# bridge (GreyLink/RDPEngine/GLRDPBridge.c): core client + built-in channels
# rdpdr, rdpsnd (silent), cliprdr, drdynvc, rdpgfx, disp, rdpei, ainput.
build_freerdp() {   # $1 = slice name, $2 = toolchain PLATFORM
  local slice="$1" platform="$2"
  local prefix="$WORK/$slice/freerdp" openssl="$WORK/$slice/openssl"
  [[ -f "$prefix/lib/libfreerdp3.a" ]] && return
  log "FreeRDP → $slice ($platform)"
  local build="$WORK/$slice/freerdp-build"
  mkdir -p "$WORK/$slice"
  rm -rf "$build"
  cmake -S "$SRC/FreeRDP-$FREERDP_VERSION" -B "$build" -G "$GENERATOR" \
    -DCMAKE_TOOLCHAIN_FILE="$SRC/FreeRDP-$FREERDP_VERSION/cmake/ios.toolchain.cmake" \
    -DPLATFORM="$platform" -DDEPLOYMENT_TARGET="$IOS_MIN" -DENABLE_BITCODE=OFF \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$prefix" \
    -DCMAKE_FIND_ROOT_PATH="$openssl" -DOPENSSL_ROOT_DIR="$openssl" -DOPENSSL_USE_STATIC_LIBS=ON \
    -DBUILD_SHARED_LIBS=OFF -DCMAKE_INTERPROCEDURAL_OPTIMIZATION=OFF -DBUILD_TESTING=OFF \
    -DWITH_CLIENT=OFF -DWITH_CLIENT_COMMON=ON -DWITH_SERVER=OFF -DWITH_SAMPLE=OFF -DWITH_SHADOW=OFF \
    -DWITH_PROXY=OFF -DWITH_PLATFORM_SERVER=OFF -DWITH_MANPAGES=OFF -DWITH_WINPR_TOOLS=OFF -DWITH_TOOLS=OFF \
    -DWITH_CHANNELS=ON -DWITH_CLIENT_CHANNELS=ON -DWITH_SERVER_CHANNELS=OFF -DBUILTIN_CHANNELS=ON \
    -DCHANNEL_RDPSND=ON -DCHANNEL_URBDRC=OFF -DCHANNEL_TSMF=OFF -DCHANNEL_AUDIN=ON -DWITH_IOSAUDIO=ON \
    -DCHANNEL_SERIAL=OFF -DCHANNEL_PARALLEL=OFF -DCHANNEL_SMARTCARD=OFF -DCHANNEL_PRINTER=OFF \
    -DCHANNEL_DRIVE=OFF -DCHANNEL_VIDEO=OFF -DCHANNEL_GEOMETRY=OFF -DCHANNEL_SSHAGENT=OFF \
    -DCHANNEL_RDPEAR=OFF -DCHANNEL_RDPEWA=OFF -DCHANNEL_LOCATION=OFF -DCHANNEL_RDP2TCP=OFF \
    -DCHANNEL_TELEMETRY=OFF -DCHANNEL_RAIL=OFF -DCHANNEL_REMDESK=OFF -DCHANNEL_ENCOMSP=OFF \
    -DWITH_FFMPEG=OFF -DWITH_SWSCALE=OFF -DWITH_DSP_FFMPEG=OFF -DWITH_CAIRO=OFF -DWITH_CUPS=OFF \
    -DWITH_PCSC=OFF -DWITH_PULSE=OFF -DWITH_ALSA=OFF -DWITH_OSS=OFF -DWITH_FUSE=OFF -DWITH_KRB5=OFF \
    -DWITH_JPEG=OFF -DWITH_PNG=OFF -DWITH_WEBP=OFF -DWITH_CJSON=OFF -DWITH_JSON_DISABLED=ON \
    -DWITH_WAYLAND=OFF -DWITH_X11=OFF -DWITH_OPENH264=OFF -DWITH_LIBSYSTEMD=OFF -DWITH_AAD=OFF \
    -DWITH_WEBVIEW=OFF -DWITH_SOXR=OFF -DWITH_URIPARSER=OFF -DWITH_SDL=OFF -DWITH_CLIENT_SDL=OFF \
    -DWITH_FAAD2=OFF -DWITH_FDK_AAC=OFF -DWITH_LAME=OFF -DWITH_OPUS=OFF -DWITH_GSM=OFF -DWITH_ICU=OFF \
    -DWITH_UNICODE_BUILTIN=ON -DUSE_UNWIND=OFF -DWITH_MBEDTLS=OFF -DWITH_OPENSSL=ON \
    -DWITH_INTERNAL_RC4=ON -DWITH_INTERNAL_MD4=ON -DWITH_INTERNAL_MD5=ON \
    -DWITH_TIMEZONE_COMPILED=ON -DWITH_TIMEZONE_FROM_FILE=OFF -DWITH_KEYBOARD_LAYOUT_FROM_FILE=OFF \
    -DWITH_BINARY_VERSIONING=OFF -DWITH_VERBOSE_WINPR_ASSERT=OFF \
    > "$WORK/$slice/freerdp-configure.log" 2>&1 || { tail -40 "$WORK/$slice/freerdp-configure.log"; die "FreeRDP configure failed for $slice (log: $WORK/$slice/freerdp-configure.log)"; }
  cmake --build "$build" --parallel "$JOBS" > "$WORK/$slice/freerdp-build.log" 2>&1 \
    || { tail -40 "$WORK/$slice/freerdp-build.log"; die "FreeRDP build failed for $slice (log: $WORK/$slice/freerdp-build.log)"; }
  cmake --install "$build" > "$WORK/$slice/freerdp-install.log" 2>&1 \
    || { tail -40 "$WORK/$slice/freerdp-install.log"; die "FreeRDP install failed for $slice"; }
  for f in lib/libfreerdp-client3.a lib/libfreerdp3.a lib/libwinpr3.a include/freerdp3 include/winpr3; do
    [[ -e "$prefix/$f" ]] || die "Missing $prefix/$f after installing FreeRDP for $slice"
  done
}

# Merge FreeRDP + OpenSSL into one static library per slice, plus a flat header tree.
merge_slice() {   # $1 = slice name
  local slice="$1" dir="$WORK/$1"
  log "Merging $slice"
  rm -rf "$dir/out"; mkdir -p "$dir/out/Headers"
  xcrun libtool -static -no_warning_for_no_symbols -o "$dir/out/libFreeRDP.a" \
    "$dir/freerdp/lib/libfreerdp-client3.a" "$dir/freerdp/lib/libfreerdp3.a" "$dir/freerdp/lib/libwinpr3.a" \
    "$dir/openssl/lib/libssl.a" "$dir/openssl/lib/libcrypto.a"
  # Sound out (rdpsnd) and microphone (audin) must use the iOS backends, not the silent fallback.
  for sym in ios_freerdp_rdpsnd_client_subsystem_entry ios_freerdp_audin_client_subsystem_entry; do
    xcrun nm "$dir/out/libFreeRDP.a" 2>/dev/null | grep -q "_$sym" || die "$sym missing from $slice: iOS audio was not built in"
  done
  cp -R "$dir/freerdp/include/freerdp3/"* "$dir/out/Headers/"
  cp -R "$dir/freerdp/include/winpr3/"* "$dir/out/Headers/"
}

# ----------------------------------------------------------------------------- build
build_openssl ios-arm64 ios64-xcrun "-mios-version-min=$IOS_MIN"
build_freerdp ios-arm64 OS64
merge_slice ios-arm64

build_openssl sim-arm64 iossimulator-arm64-xcrun "-mios-simulator-version-min=$IOS_MIN"
build_freerdp sim-arm64 SIMULATORARM64
merge_slice sim-arm64

SIM_LIB="$WORK/sim-arm64/out/libFreeRDP.a"
if [[ "$SIMULATOR_X86_64" == "1" ]]; then
  build_openssl sim-x86_64 iossimulator-x86_64-xcrun "-mios-simulator-version-min=$IOS_MIN"
  build_freerdp sim-x86_64 SIMULATOR64
  merge_slice sim-x86_64
  log "Creating universal simulator library"
  mkdir -p "$WORK/sim-universal"
  xcrun lipo -create "$WORK/sim-arm64/out/libFreeRDP.a" "$WORK/sim-x86_64/out/libFreeRDP.a" \
    -output "$WORK/sim-universal/libFreeRDP.a"
  SIM_LIB="$WORK/sim-universal/libFreeRDP.a"
fi

log "Creating Vendor/FreeRDP.xcframework"
rm -rf "$OUT/FreeRDP.xcframework"
xcodebuild -create-xcframework \
  -library "$WORK/ios-arm64/out/libFreeRDP.a" -headers "$WORK/ios-arm64/out/Headers" \
  -library "$SIM_LIB" -headers "$WORK/sim-arm64/out/Headers" \
  -output "$OUT/FreeRDP.xcframework" >/dev/null

cat > "$OUT/FreeRDP-VERSIONS.txt" <<EOF
FreeRDP $FREERDP_VERSION (Apache-2.0) — https://github.com/FreeRDP/FreeRDP
OpenSSL $OPENSSL_VERSION (Apache-2.0) — https://www.openssl.org
Built $(date -u +%Y-%m-%dT%H:%M:%SZ) for iOS $IOS_MIN+
EOF

log "Done: $OUT/FreeRDP.xcframework"
echo "Next: add it to the GreyLink target (Frameworks, Libraries, and Embedded Content → Do Not Embed) and build."
