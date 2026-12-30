#!/usr/bin/env bash
# Run the same checks as CI locally.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
cd "$HERE"

files=(90-hotspot-firewall install.sh uninstall.sh tests/test.sh check.sh hotspot-firewall-common.sh)

if ! command -v shellcheck >/dev/null 2>&1; then
    echo "ERROR: shellcheck is not installed." >&2
    exit 1
fi

shellcheck "${files[@]}"
for f in "${files[@]}"; do
    bash -n "$f"
done
./tests/test.sh
