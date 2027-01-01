#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/modules
dir=$(mktemp -d /tmp/aiwatch.XXXXXXXX)
trap 'if [[ -n "${pid:-}" ]]; then kill "$pid" 2>/dev/null || true; fi' EXIT
xcrun swiftc -module-cache-path "$PWD/build/modules" Sources/Discovery.swift Sources/Clash.swift Tests/main.swift -o "$dir/test"
python3 -IB Tests/fixture.py "$dir" &
pid=$!
for n in {1..50}; do [[ -S "$dir/fixture.sock" ]] && break; sleep .1; done
"$dir/test" "$dir"
wait "$pid"
pid=
