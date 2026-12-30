#!/bin/sh
set -eu
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cache="${CACHE:-$tmp/cache}"
/usr/bin/python3 -IB test_monitor.py
/usr/bin/python3 -IB tests/test_history.py
swiftc -module-cache-path "$cache" -parse-as-library LocalAdvisor.swift tests/AdvisorTests.swift -o "$tmp/advisor"
"$tmp/advisor"
swiftc -module-cache-path "$cache" -parse-as-library -D PREVIEW History.swift Domain.swift Supervision.swift LocalAdvisor.swift tests/Preview.swift tests/AppTests.swift -o "$tmp/appchecks"
"$tmp/appchecks"
case "${1:-}" in
    --smoke|--smoke-manual) "$tmp/advisor" "$1" ;;
esac
