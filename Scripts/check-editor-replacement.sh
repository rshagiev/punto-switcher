#!/bin/bash
# Opt-in AppKit check. Requires Accessibility and briefly focuses a test window.
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/punto-editor.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT
scenarios=(normal ignored delayed slowSelection stale)
if [[ "${1:-}" == --typing ]]; then
    # Extra opt-in: switches system layout inside the fixture, restores on exit.
    swiftc -O -emit-library -static -emit-module -module-name PuntoCore \
        -emit-module-path "$work/PuntoCore.swiftmodule" Sources/PuntoCore/*.swift -o "$work/libPuntoCore.a"
    swiftc -O -D CHECK_TYPING -I "$work" -L "$work" -lPuntoCore \
        Sources/PuntoNative/{ConversionDiagnostics,ConversionFeedback,KeyboardEngine,KeyboardPermission,Layouts,LocalActivity,LunaClient,Settings,TextAccess}.swift \
        Tests/PuntoNativeTests/EditorReplacement.swift -o "$work/editor"
    scenarios+=(early burst boundary fallback reset)
else
    swiftc Sources/PuntoNative/{Layouts,TextAccess}.swift Tests/PuntoNativeTests/EditorReplacement.swift -o "$work/editor"
fi
for scenario in "${scenarios[@]}"; do
    "$work/editor" "$scenario"
done
