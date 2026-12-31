#!/usr/bin/env bash
# Install the dynamic hotspot firewall dispatcher for NetworkManager + UFW.
#
# This script only installs (or upgrades) the dispatcher and its shared
# library. It does not delete or rewrite existing UFW rules.

set -euo pipefail

# NM_HOTSPOT_DISPATCHER_DIR is an internal test seam: when set, installation
# targets that directory, skips the root check and keeps the caller's ownership.
if [ -z "${NM_HOTSPOT_DISPATCHER_DIR:-}" ] && [ "${EUID:-$(id -u)}" -ne 0 ]; then
    echo "This installer must be run as root: sudo $0" >&2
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

SOURCE="$SCRIPT_DIR/90-hotspot-firewall"
DISPATCHER_DIR="${NM_HOTSPOT_DISPATCHER_DIR:-/etc/NetworkManager/dispatcher.d}"
TARGET="$DISPATCHER_DIR/90-hotspot-firewall"
LIB_TARGET="$DISPATCHER_DIR/hotspot-firewall-common.sh"

for cmd in bash nmcli ip iptables logger ufw install; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo "ERROR: required command not found: $cmd" >&2
        exit 1
    fi
done

if [ ! -d "$DISPATCHER_DIR" ]; then
    echo "ERROR: $DISPATCHER_DIR does not exist. Is NetworkManager installed?" >&2
    exit 1
fi

if [ "$(nmcli -t -f RUNNING general 2>/dev/null || true)" != "running" ]; then
    echo "ERROR: NetworkManager does not appear to be running." >&2
    exit 1
fi

for script in "$SOURCE" "$LIBRARY"; do
    bash -n "$script"
done

if ! iptables -w -S ufw-user-input >/dev/null 2>&1 ||
   ! iptables -w -S ufw-user-forward >/dev/null 2>&1; then
    echo "WARNING: UFW iptables chains were not found."
    echo "         UFW may be disabled or not using the iptables backend."
    echo "         The dispatcher will be installed but will do nothing until"
    echo "         UFW is active with its ufw-user-* chains."
fi

stage_install() {
    local src="$1" dest="$2" mode="$3"
    if [ -n "${NM_HOTSPOT_DISPATCHER_DIR:-}" ]; then
        install -m "$mode" "$src" "$dest.new"
    else
        install -o root -g root -m "$mode" "$src" "$dest.new"
    fi
}

publish_install() {
    mv -f "$1.new" "$1"
}

# Install atomically: no partial script for the dispatcher to execute. The
# library is replaced before the dispatcher so a new dispatcher always finds
# its matching sibling library.
stage_install "$LIBRARY" "$LIB_TARGET" 644
stage_install "$SOURCE" "$TARGET" 755
publish_install "$LIB_TARGET"
publish_install "$TARGET"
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
