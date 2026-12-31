#!/usr/bin/env bash
# Install the dynamic hotspot firewall dispatcher for NetworkManager + UFW.
#
# This script only installs (or upgrades) the dispatcher and its shared
# library. It does not delete or rewrite existing UFW rules.

set -euo pipefail

if [ "${EUID:-$(id -u)}" -ne 0 ]; then
    echo "This installer must be run as root: sudo $0" >&2
    exit 1
fi

HERE="$(cd "$(dirname "$0")" && pwd)"
SOURCE="$HERE/90-hotspot-firewall"
LIB_SOURCE="$HERE/hotspot-firewall-common.sh"
TARGET="/etc/NetworkManager/dispatcher.d/90-hotspot-firewall"
LIB_TARGET="/etc/NetworkManager/dispatcher.d/hotspot-firewall-common.sh"

if [ ! -r "$LIB_SOURCE" ]; then
    echo "ERROR: shared library is missing or unreadable: $LIB_SOURCE" >&2
    exit 1
fi
# shellcheck source=hotspot-firewall-common.sh
. "$LIB_SOURCE"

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
bash -n "$LIB_SOURCE"

if ! iptables -w -S ufw-user-input >/dev/null 2>&1 ||
   ! iptables -w -S ufw-user-forward >/dev/null 2>&1; then
    echo "WARNING: UFW iptables chains were not found."
    echo "         UFW may be disabled or not using the iptables backend."
    echo "         The dispatcher will be installed but will do nothing until"
    echo "         UFW is active with its ufw-user-* chains."
fi

# Install atomically: no partial script for the dispatcher to execute. The
# library is replaced before the dispatcher so a new dispatcher always finds
# its matching sibling library.
install -o root -g root -m 644 "$LIB_SOURCE" "$LIB_TARGET.new"
install -o root -g root -m 755 "$SOURCE" "$TARGET.new"
mv -f "$LIB_TARGET.new" "$LIB_TARGET"
mv -f "$TARGET.new" "$TARGET"
echo "Installed $TARGET"

# Reconcile immediately: this adds rules if a hotspot is already active and
# otherwise just clears any stale state.
if ! "$TARGET" "" up; then
    echo "WARNING: dispatcher ran but at least one iptables rule failed; see: journalctl -t $TAG" >&2
fi

echo
echo "Current dynamic rules (tag: $TAG):"
rules="$(list_tagged_rules)"
if [ -n "$rules" ]; then
    printf '%s\n' "$rules"
else
    echo "(none - no active shared-mode Wi-Fi hotspot)"
fi

echo
echo "Recent dispatcher log:"
if command -v journalctl >/dev/null 2>&1; then
    journalctl -t "$TAG" -n 5 --no-pager 2>/dev/null || true
fi
