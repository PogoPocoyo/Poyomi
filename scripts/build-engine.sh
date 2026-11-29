#!/usr/bin/env bash
# Xcode build phase: compile the existing source engine for this Apple SDK.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
NATIVE_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
export PATH="$HOME/.cargo/bin:$PATH"
command -v cargo >/dev/null || { echo 'Install Rust with rustup before building Poyomi.' >&2; exit 1; }
command -v rustup >/dev/null || { echo 'rustup is required to select the Apple target.' >&2; exit 1; }
: "${DERIVED_FILE_DIR:?Run this script from the Poyomi Xcode target}"
case "${PLATFORM_NAME:-}" in
  iphonesimulator) SDK=iphonesimulator ;;
  iphoneos) SDK=iphoneos ;;
  *) echo 'Only iOS and iOS Simulator builds are supported.' >&2; exit 1 ;;
esac
export SDKROOT="$(xcrun --sdk "$SDK" --show-sdk-path)"
export IPHONEOS_DEPLOYMENT_TARGET="${IPHONEOS_DEPLOYMENT_TARGET:-16.0}"
export CARGO_TARGET_DIR="${POYOMI_RUST_TARGET_DIR:-$NATIVE_ROOT/engine/target}"
export CRATE_CC_NO_DEFAULTS=1
# cc-rs otherwise treats quotes in CFLAGS as literal SDK-path characters.
export CC_SHELL_ESCAPED_FLAGS=1
CLANG="$(xcrun --sdk "$SDK" --find clang)"
LIBRARIES=()
for arch in ${ARCHS:-$(uname -m)}; do
  case "$SDK:$arch" in
    iphoneos:arm64) target=aarch64-apple-ios; clang_target="arm64-apple-ios${IPHONEOS_DEPLOYMENT_TARGET}" ;;
    iphonesimulator:arm64) target=aarch64-apple-ios-sim; clang_target="arm64-apple-ios${IPHONEOS_DEPLOYMENT_TARGET}-simulator" ;;
    iphonesimulator:x86_64) target=x86_64-apple-ios; clang_target="x86_64-apple-ios${IPHONEOS_DEPLOYMENT_TARGET}-simulator" ;;
    *) echo "Unsupported Apple architecture: $SDK:$arch" >&2; exit 1 ;;
  esac
  rustup target list --installed | /usr/bin/grep -qx "$target" || {
    echo "Install the Rust target first: rustup target add $target" >&2; exit 1;
  }
  env "CC_${target//-/_}=$CLANG" "CFLAGS_${target//-/_}=-O2 -target $clang_target -isysroot \"$SDKROOT\"" \
    cargo build --locked --manifest-path "$NATIVE_ROOT/engine/Cargo.toml" --lib --release --target "$target"
  LIBRARIES+=("$CARGO_TARGET_DIR/$target/release/libpoyomi_source_engine.a")
done
mkdir -p "$DERIVED_FILE_DIR"
if [ "${#LIBRARIES[@]}" -eq 1 ]; then
  cp "${LIBRARIES[0]}" "$DERIVED_FILE_DIR/libpoyomi_source_engine.a"
else
  xcrun lipo -create "${LIBRARIES[@]}" -output "$DERIVED_FILE_DIR/libpoyomi_source_engine.a"
fi
