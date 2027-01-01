#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# --input-soak runs the longer synthetic pointer and settings stress test.
if [[ $# -gt 1 || ( $# -eq 1 && "$1" != --input-soak ) ]]; then
    echo "Usage: $0 [--input-soak]" >&2
    exit 2
fi

check_dir="$(mktemp -d "${TMPDIR:-/tmp}/punto-self-learning.XXXXXX")"
trap 'rm -rf -- "$check_dir"' EXIT

swiftc -emit-library -static -emit-module -module-name PuntoCore \
    -emit-module-path "$check_dir/PuntoCore.swiftmodule" \
    Sources/PuntoCore/*.swift -o "$check_dir/libPuntoCore.a"
swiftc -I "$check_dir" -L "$check_dir" -lPuntoCore \
    Sources/PuntoNative/{ConversionDiagnostics,ConversionFeedback,KeyboardEngine,KeyboardPermission,Layouts,LocalActivity,LunaClient,Settings,TextAccess}.swift \
    Scripts/ConversionChord.swift Tests/PuntoNativeTests/SelfLearningChecks.swift -o "$check_dir/check"
"$check_dir/check" "$check_dir" "$PWD/Resources" "$@"
