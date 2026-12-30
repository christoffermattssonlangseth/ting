#!/bin/zsh
# Generate the two Swift modules and one static XCFramework for apple/TingCore.
set -euo pipefail
export PATH="/opt/homebrew/opt/rustup/bin:$HOME/.cargo/bin:$PATH"
export CARGO_NET_OFFLINE=true
ROOT=${0:A:h:h}
cd "$ROOT"
PKG="$ROOT/apple/TingCore"
export CARGO_TARGET_DIR="$ROOT/target"
PROFILE=${PROFILE:-release}
case "$PROFILE" in
  release) BUILD=(--release) ;;
  debug) BUILD=() ;;
  *) echo "PROFILE must be release or debug" >&2; exit 1 ;;
esac
TARGETS=(aarch64-apple-ios aarch64-apple-ios-sim aarch64-apple-darwin)
export IPHONEOS_DEPLOYMENT_TARGET=17.0
export MACOSX_DEPLOYMENT_TARGET=14.0

for t in $TARGETS; do
  echo "Building ting-core for $t ($PROFILE)"
  cargo build --locked -p ting-core --lib "${BUILD[@]}" --target "$t"
done

# Library mode reads both sets of UniFFI metadata from the host dylib.
WORK=$(mktemp -d "$CARGO_TARGET_DIR/ting-swift.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
GEN="$WORK/generated"
HDR="$WORK/headers"
mkdir -p "$GEN" "$HDR"
cargo run --locked --quiet -p ting-core --bin uniffi-bindgen -- generate \
  --library "$CARGO_TARGET_DIR/aarch64-apple-darwin/$PROFILE/libting_core.dylib" \
  --language swift --no-format --out-dir "$GEN"

# One Clang module gives the two wrappers the same RustBuffer and RustCallStatus.
cp "$GEN/lunta_coreFFI.h" "$GEN/ting_coreFFI.h" "$HDR/"
cat > "$HDR/module.modulemap" <<'MAP'
module TingCoreFFI {
    header "lunta_coreFFI.h"
    header "ting_coreFFI.h"
    export *
    use "Darwin"
    use "_Builtin_stdbool"
    use "_Builtin_stdint"
}
MAP
sed 's/lunta_coreFFI/TingCoreFFI/g' "$GEN/lunta_core.swift" > "$WORK/LuntaCore.swift"
# UniFFI references Library, PaperMeta and CoreError through Lunta's public converters.
{
  echo 'import LuntaCore'
  sed 's/ting_coreFFI/TingCoreFFI/g' "$GEN/ting_core.swift"
} > "$WORK/TingCore.swift"

# libting_core.a already contains lunta_core. Never link a second Rust archive.
LIBS=()
for t in $TARGETS; do
  LIBS+=(-library "$CARGO_TARGET_DIR/$t/$PROFILE/libting_core.a" -headers "$HDR")
done
xcodebuild -create-xcframework "${LIBS[@]}" -output "$WORK/TingCoreFFI.xcframework"
mkdir -p "$PKG/Sources/LuntaCore" "$PKG/Sources/TingCore"
rm -rf "$PKG/TingCoreFFI.xcframework"
mv "$WORK/TingCoreFFI.xcframework" "$PKG/"
for module in LuntaCore TingCore; do
  mv "$WORK/$module.swift" "$PKG/Sources/$module/"
done
echo "Built $PKG"
