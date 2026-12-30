#!/bin/sh
set -eu
cd "$(dirname "$0")"
app="${1:?Pass a path to a new app bundle}"
case "$app" in *.app) ;; *) echo 'Expected .app path' >&2; exit 1;; esac
if [ -e "$app" ]; then echo 'Use an unused output path.' >&2; exit 1; fi
umask 077
if [ -z "${CACHE:-}" ]; then CACHE=$(mktemp -d); trap 'rm -rf "$CACHE"' EXIT; fi
res="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$res"
cp Info.plist "$app/Contents/"
cp Art/Supervision.icns Art/Lens.png "$res/"
set -- -parse-as-library -target arm64-apple-macos26.0 -module-cache-path "$CACHE"
if [ "${PREVIEW:-}" = 1 ]; then
    set -- "$@" -D PREVIEW tests/Preview.swift
    sed -i '' 's/local.open-supervision.monitor/local.open-supervision.preview/g;s/>Open Supervision</>Supervision Preview</g' "$app/Contents/Info.plist"
    bin="Supervision Preview"
else
    cp monitor.py history.py "$res/"
    bin="Open Supervision"
fi
swiftc "$@" *.swift -o "$app/Contents/MacOS/$bin"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
plutil -lint "$app/Contents/Info.plist"
