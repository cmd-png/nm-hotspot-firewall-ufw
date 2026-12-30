#!/usr/bin/env bash
# Install the dynamic hotspot firewall dispatcher for NetworkManager + UFW.
#
# This script only installs (or upgrades) the dispatcher script. It does not
# delete or rewrite existing UFW rules.

set -euo pipefail

if [ "${EUID:-$(id -u)}" -ne 0 ]; then
    echo "This installer must be run as root: sudo $0" >&2
    exit 1
fi

HERE="$(cd "$(dirname "$0")" && pwd)"
SOURCE="$HERE/90-hotspot-firewall"
TARGET="/etc/NetworkManager/dispatcher.d/90-hotspot-firewall"
TAG="nm-hotspot-fw"

for cmd in bash nmcli ip iptables logger ufw install; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo "ERROR: required command not found: $cmd" >&2
        exit 1
    fi
done

if [ ! -d /etc/NetworkManager/dispatcher.d ]; then
    echo "ERROR: /etc/NetworkManager/dispatcher.d does not exist. Is NetworkManager installed?" >&2
    exit 1
fi

if [ "$(nmcli -t -f RUNNING general 2>/dev/null || true)" != "running" ]; then
    echo "ERROR: NetworkManager does not appear to be running." >&2
    exit 1
fi

bash -n "$SOURCE"

if ! iptables -w -S ufw-user-input >/dev/null 2>&1 ||
   ! iptables -w -S ufw-user-forward >/dev/null 2>&1; then
    echo "WARNING: UFW iptables chains were not found."
    echo "         UFW may be disabled or not using the iptables backend."
    echo "         The dispatcher will be installed but will do nothing until"
    echo "         UFW is active with its ufw-user-* chains."
fi

# Install atomically: no partial script for the dispatcher to execute.
install -o root -g root -m 755 "$SOURCE" "$TARGET.new"
mv -f "$TARGET.new" "$TARGET"
echo "Installed $TARGET"

# Reconcile immediately: this adds rules if a hotspot is already active and
# otherwise just clears any stale state.
if ! "$TARGET" "" up; then
    echo "WARNING: dispatcher ran but at least one iptables rule failed; see: journalctl -t $TAG" >&2
fi

echo
echo "Current dynamic rules (tag: $TAG):"
found=0
for spec in "ufw-user-input" "ufw-user-forward"; do
    if iptables -w -S "$spec" 2>/dev/null | grep -F -- "$TAG"; then
        found=1
    fi
done
if iptables -w -t nat -S POSTROUTING 2>/dev/null | grep -F -- "$TAG"; then
    found=1
fi

if [ "$found" -eq 0 ]; then
    echo "(none - no active shared-mode Wi-Fi hotspot)"
fi

echo
echo "Recent dispatcher log:"
if command -v journalctl >/dev/null 2>&1; then
    journalctl -t "$TAG" -n 5 --no-pager 2>/dev/null || true
fi
