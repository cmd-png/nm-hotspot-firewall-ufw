#!/usr/bin/env bash
# Remove the dynamic hotspot firewall dispatcher, shared library and runtime rules.

set -euo pipefail

if [ "${EUID:-$(id -u)}" -ne 0 ]; then
    echo "This uninstaller must be run as root: sudo $0" >&2
    exit 1
fi

HERE="$(cd "$(dirname "$0")" && pwd)"
LIB_SOURCE="$HERE/hotspot-firewall-common.sh"
if [ ! -r "$LIB_SOURCE" ]; then
    echo "ERROR: shared library is missing or unreadable: $LIB_SOURCE" >&2
    exit 1
fi
# shellcheck source=hotspot-firewall-common.sh
. "$LIB_SOURCE"

TARGET="/etc/NetworkManager/dispatcher.d/90-hotspot-firewall"
LIB_TARGET="/etc/NetworkManager/dispatcher.d/hotspot-firewall-common.sh"

if [ -x "$TARGET" ]; then
    "$TARGET" --cleanup || true
fi

rm -f "$TARGET" "$TARGET.new" "$LIB_TARGET" "$LIB_TARGET.new"
rm -rf -- "${STATE_DIR:?}"

# Reloading UFW guarantees that no tagged runtime rules remain in the live
# chains, even if the state file was lost or the script failed mid-apply.
if command -v ufw >/dev/null 2>&1 && command -v iptables >/dev/null 2>&1; then
    if iptables -w -S ufw-user-input >/dev/null 2>&1; then
        ufw reload >/dev/null 2>&1 || true
    fi
fi

if command -v iptables >/dev/null 2>&1; then
    if [ -n "$(list_tagged_rules)" ]; then
        echo "WARNING: tagged rules are still present; run 'sudo ufw reload' and check manually." >&2
        exit 1
    fi
fi

echo "Removed $TARGET and dynamic hotspot firewall rules."
