#!/bin/zsh
# Tests the move of a local library into iCloud on plain folders (compiles two files, no app build).
set -euo pipefail
ROOT=${0:A:h:h}
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
swiftc -swift-version 5 -o "$WORK/move-tests" "$ROOT/apple/Shared/CloudLibrary.swift" "$ROOT/apple/move-tests/main.swift"
"$WORK/move-tests"
