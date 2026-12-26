#!/bin/bash
# Opt-in AppKit integration check; requires Accessibility and focuses only its own fixture.
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/punto-feedback.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT
swiftc -O Sources/PuntoNative/{Layouts,TextAccess,ConversionFeedback}.swift \
    Tests/PuntoNativeTests/ConversionFeedbackChecks.swift -o "$work/feedback"
"$work/feedback"
