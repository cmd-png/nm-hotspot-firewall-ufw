#!/usr/bin/env bash
# Remove the dynamic hotspot firewall dispatcher and its runtime rules.

set -euo pipefail

if [ "${EUID:-$(id -u)}" -ne 0 ]; then
    echo "This uninstaller must be run as root: sudo $0" >&2
    exit 1
fi

TARGET="/etc/NetworkManager/dispatcher.d/90-hotspot-firewall"
STATE_DIR="/run/nm-hotspot-firewall"
TAG="nm-hotspot-fw"

if [ -x "$TARGET" ]; then
    "$TARGET" --cleanup || true
fi

rm -f "$TARGET" "$TARGET.new"
rm -rf -- "${STATE_DIR:?}"

# Reloading UFW guarantees that no tagged runtime rules remain in the live
# chains, even if the state file was lost or the script failed mid-apply.
if command -v ufw >/dev/null 2>&1 && command -v iptables >/dev/null 2>&1; then
    if iptables -w -S ufw-user-input >/dev/null 2>&1; then
        ufw reload >/dev/null 2>&1 || true
    fi
fi

if command -v iptables >/dev/null 2>&1; then
    leftover=0
    for spec in "ufw-user-input" "ufw-user-forward"; do
        if iptables -w -S "$spec" 2>/dev/null | grep -F -- "$TAG" >/dev/null; then
            leftover=1
        fi
    done
    if iptables -w -t nat -S POSTROUTING 2>/dev/null | grep -F -- "$TAG" >/dev/null; then
        leftover=1
    fi
    if [ "$leftover" -eq 1 ]; then
        echo "WARNING: tagged rules are still present; run 'sudo ufw reload' and check manually." >&2
        exit 1
    fi
fi

echo "Removed $TARGET and dynamic hotspot firewall rules."
