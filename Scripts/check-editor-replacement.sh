#!/bin/bash
# Opt-in AppKit check. Requires Accessibility and briefly focuses a test window.
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/punto-editor.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT
scenarios=(normal ignored delayed slowSelection stale)
if [[ "${1:-}" == --typing || "${1:-}" == --double-shift ]]; then
    # Extra opt-in: switches system layout inside the fixture, restores on exit.
    swiftc -O -emit-library -static -emit-module -module-name PuntoCore \
        -emit-module-path "$work/PuntoCore.swiftmodule" Sources/PuntoCore/*.swift -o "$work/libPuntoCore.a"
    swiftc -O -D CHECK_TYPING -I "$work" -L "$work" -lPuntoCore \
        Sources/PuntoNative/{ConversionDiagnostics,ConversionFeedback,KeyboardEngine,KeyboardPermission,Layouts,LocalActivity,LunaClient,Settings,TextAccess}.swift \
        Tests/PuntoNativeTests/EditorReplacement.swift -o "$work/editor"
    if [[ "${1:-}" == --double-shift ]]; then
        scenarios=(doubleShiftWord doubleShiftSelection)
    else
        scenarios+=(early burst boundary fallback reset doubleShiftWord doubleShiftSelection)
    fi
else
    swiftc Sources/PuntoNative/{Layouts,TextAccess}.swift Tests/PuntoNativeTests/EditorReplacement.swift -o "$work/editor"
fi
for scenario in "${scenarios[@]}"; do
    if [[ "$scenario" == doubleShift* ]]; then
        # GUI launch of an isolated bundled fixture, rather than asking a CLI
        # accessory process to steal keyboard focus. All events are PID-scoped.
        fixture="$work/PuntoGestureFixture.app"
        mkdir -p "$fixture/Contents/MacOS"
        cp "$work/editor" "$fixture/Contents/MacOS/editor"
        cat > "$fixture/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>editor</string>
<key>CFBundleIdentifier</key><string>dev.rshagiev.PuntoGestureFixture</string>
<key>CFBundleName</key><string>Punto Gesture Fixture</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
        codesign --force --sign - "$fixture" >/dev/null 2>&1
        log="$work/$scenario.log"
        touch "$log"
        # GUI parent only owns the synthetic field. A CLI probe inherits the
        # user's already-authorized development runner's Accessibility permissions.
        open -n -W --stdout "$log" --stderr "$log" --env "PUNTO_FIXTURE_DIR=$work" --env "PUNTO_FIXTURE_RESOURCES=$PWD/Resources" "$fixture" --args "$scenario" --external-parent &
        launch=$!
        ready="$work/ready-$scenario"
        for i in {1..100}; do [[ -s "$ready" ]] && break; sleep 0.05; done
        if [[ ! -s "$ready" ]]; then wait "$launch" || true; cat "$log"; exit 1; fi
        status=0
        PUNTO_FIXTURE_DIR="$work" PUNTO_FIXTURE_RESOURCES="$PWD/Resources" "$work/editor" "$scenario" --probe-external "$(cat "$ready")" || status=$?
        printf '%s' "$status" > "$work/result-$scenario.tmp"
        mv "$work/result-$scenario.tmp" "$work/result-$scenario"
        wait "$launch"
        cat "$log"
        grep -q "^PASS $scenario " "$log"
    else
        "$work/editor" "$scenario"
    fi
done
