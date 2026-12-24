#!/bin/bash
# Opt-in AppKit check. Requires Accessibility and briefly focuses a test window.
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/punto-editor.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT
swiftc Sources/PuntoNative/{Layouts,TextAccess}.swift Tests/PuntoNativeTests/EditorReplacement.swift -o "$work/editor"
for scenario in normal ignored delayed stale; do
    "$work/editor" "$scenario"
done
