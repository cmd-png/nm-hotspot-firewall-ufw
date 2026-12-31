#!/usr/bin/env bash
# Remove the dynamic hotspot firewall dispatcher, shared library and runtime rules.

set -euo pipefail

# NM_HOTSPOT_DISPATCHER_DIR is an internal test seam: when set, uninstallation
# targets that directory and skips the root check.
if [ -z "${NM_HOTSPOT_DISPATCHER_DIR:-}" ] && [ "${EUID:-$(id -u)}" -ne 0 ]; then
    echo "This uninstaller must be run as root: sudo $0" >&2
    exit 1
fi

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
LIBRARY="$SCRIPT_DIR/hotspot-firewall-common.sh"
if [ ! -r "$LIBRARY" ]; then
    echo "ERROR: shared library is missing or unreadable: $LIBRARY" >&2
    exit 1
fi
# shellcheck source=hotspot-firewall-common.sh
. "$LIBRARY"

DISPATCHER_DIR="${NM_HOTSPOT_DISPATCHER_DIR:-/etc/NetworkManager/dispatcher.d}"
TARGET="$DISPATCHER_DIR/90-hotspot-firewall"
LIB_TARGET="$DISPATCHER_DIR/hotspot-firewall-common.sh"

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
