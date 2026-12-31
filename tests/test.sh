#!/usr/bin/env bash
# Mock-based regression test for 90-hotspot-firewall (no root required).
set -euo pipefail

BASE="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$BASE/90-hotspot-firewall"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin" "$TMP/state"

cat >"$TMP/bin/logger" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${LOGGER_LOG:-/dev/null}"
EOF

cat >"$TMP/bin/iptables" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$IPT_LOG"
if [[ -n "${FAIL_MATCH:-}" && "$*" == *"$FAIL_MATCH"* ]]; then
    echo "mock iptables failure" >&2
    exit 1
fi
if [[ " $* " == *" -S "* ]]; then
    if [[ "${UFW_CHAINS:-1}" == 0 && "$*" == *"ufw-user-"* ]]; then
        exit 1
    fi
    case "$*" in
        *"-t nat -S POSTROUTING"*) printf '%s\n' "${IPT_S_NAT:-}" ;;
        *"-S ufw-user-input"*) printf '%s\n' "${IPT_S_INPUT:-}" ;;
        *"-S ufw-user-forward"*) printf '%s\n' "${IPT_S_FORWARD:-}" ;;
    esac
    exit 0
fi
exit 0
EOF

cat >"$TMP/bin/nmcli" <<'EOF'
#!/usr/bin/env bash
case "$*" in
    *"connection show --active"*)
        printf '%s\n' "${ACTIVE_CONNS:-}"
        ;;
    *"802-11-wireless.mode connection show uuid"*)
        printf '%s\n' "${AP_MODE:-ap}"
        ;;
    *"ipv4.method connection show uuid"*)
        printf '%s\n' "${SHARED_METHOD:-shared}"
        ;;
    *"-f DEVICE,TYPE,STATE device"*)
        printf '%s\n' "${DEVICES:-}"
        ;;
esac
EOF

cat >"$TMP/bin/ip" <<'EOF'
#!/usr/bin/env bash
case "$*" in
    *"-4 -o addr show dev"*)
        printf '3: wlan0    inet %s scope global dynamic\n' "${HOT_ADDR:-10.42.0.1/24}"
        ;;
    *"route show dev"*"proto kernel scope link"*)
        printf '%s dev wlan0 proto kernel scope link src 10.42.0.1 metric 600\n' "${HOT_NET:-10.42.0.0/24}"
        ;;
    *"-4 route show default"*)
        printf '%s\n' "${DEFAULTS:-default via 192.168.1.1 dev enp0s20f0u1 proto dhcp metric 100}"
        ;;
esac
EOF

chmod +x "$TMP/bin/"*

export PATH="$TMP/bin:$PATH"
export NM_HOTSPOT_STATE_DIR="$TMP/state"
export IPT_LOG="$TMP/iptables.log"
export LOGGER_LOG="$TMP/logger.log"
export ACTIVE_CONNS=$'hotspot-uuid:802-11-wireless:wlan0\neth-uuid:802-3-ethernet:enp0s20f0u1'
export DEVICES=$'wlan0:wifi:connected\nenp0s20f0u1:ethernet:connected\nenp6s0:ethernet:unavailable'

pass=0
fail=0
check() {
    local name="$1"
    shift
    if "$@"; then
        echo "PASS: $name"
        pass=$((pass + 1))
    else
        echo "FAIL: $name"
        fail=$((fail + 1))
    fi
}
has() { grep -Fq -- "$1" "$IPT_LOG"; }
not_has() { ! grep -Fq -- "$1" "$IPT_LOG"; }
logged() { grep -Fq -- "$1" "$LOGGER_LOG"; }
not_logged() { ! grep -Fq -- "$1" "$LOGGER_LOG"; }
reset_logs() {
    : >"$IPT_LOG"
    : >"$LOGGER_LOG"
}
copy_dispatcher() {
    local dest="$1"
    mkdir -p "$dest"
    cp "$SCRIPT" "$dest/90-hotspot-firewall"
    if [ "${2:-0}" = 1 ]; then
        cp "$BASE/hotspot-firewall-common.sh" "$dest/"
    fi
}

# 1. Hotspot up: five inserts, upstream chosen, state written.
: >"$IPT_LOG"
"$SCRIPT" wlan0 up
check "up: DHCP broadcast rule (no destination restriction)" has '-I ufw-user-input 1 -i wlan0 -p udp --dport 67 -m comment --comment nm-hotspot-fw -j ACCEPT'
check "up: DNS UDP rule" has '-I ufw-user-input 1 -i wlan0 -d 10.42.0.1 -p udp --dport 53'
check "up: DNS TCP rule" has '-I ufw-user-input 1 -i wlan0 -d 10.42.0.1 -p tcp --dport 53'
check "up: forward rule" has '-I ufw-user-forward 1 -i wlan0 -o enp0s20f0u1 -s 10.42.0.0/24 -m comment --comment nm-hotspot-fw -j ACCEPT'
check "up: NAT rule" has '-t nat -I POSTROUTING 1 -s 10.42.0.0/24 -o enp0s20f0u1 -m comment --comment nm-hotspot-fw -j MASQUERADE'
check "up: state has upstream" grep -qx 'UPSTREAM_IFACE=enp0s20f0u1' "$TMP/state/state"
check "up: state has no connection UUID" test -z "$(grep '^HOTSPOT_UUID=' "$TMP/state/state")"

# 2. Physical uplink preferred over lower-metric TUN default.
: >"$IPT_LOG"
export DEFAULTS=$'default dev singbox_tun metric 10\ndefault via 192.168.1.1 dev enp0s20f0u1 metric 100'
export DEVICES=$'wlan0:wifi:connected\nenp0s20f0u1:ethernet:connected\nsingbox_tun:tun:connected'
"$SCRIPT" wlan0 reapply
check "refresh: old upstream rules removed" has '-D ufw-user-forward -i wlan0 -o enp0s20f0u1 -s 10.42.0.0/24'
check "refresh: TUN ignored in favor of physical uplink" has '-I ufw-user-forward 1 -i wlan0 -o enp0s20f0u1 -s 10.42.0.0/24'
check "refresh: never uses TUN as upstream" not_has 'singbox_tun'

# 3. Upstream interface changes: old rules removed, new ones installed.
: >"$IPT_LOG"
export DEFAULTS=$'default via 192.168.2.1 dev enp1s0 proto dhcp metric 100'
export DEVICES=$'wlan0:wifi:connected\nenp1s0:ethernet:connected'
"$SCRIPT" enp1s0 up
check "upstream change: old forward removed" has '-D ufw-user-forward -i wlan0 -o enp0s20f0u1 -s 10.42.0.0/24'
check "upstream change: old NAT removed" has '-t nat -D POSTROUTING -s 10.42.0.0/24 -o enp0s20f0u1'
check "upstream change: new forward added" has '-I ufw-user-forward 1 -i wlan0 -o enp1s0 -s 10.42.0.0/24'
check "upstream change: new NAT added" has '-t nat -I POSTROUTING 1 -s 10.42.0.0/24 -o enp1s0'

# 4. Hotspot down: all tagged rules removed and nothing re-added, even if
#    nmcli still briefly reports the connection as active.
: >"$IPT_LOG"
"$SCRIPT" wlan0 down
check "down: forward deleted" has '-D ufw-user-forward -i wlan0 -o enp1s0 -s 10.42.0.0/24'
check "down: NAT deleted" has '-t nat -D POSTROUTING -s 10.42.0.0/24 -o enp1s0'
check "down: no inserts" not_has '-I '
check "down: state removed" test ! -e "$TMP/state/state"

# 5. No upstream: only DHCP/DNS rules, no forward/NAT.
: >"$IPT_LOG"
export DEFAULTS=" "
export DEVICES=$'wlan0:wifi:connected'
"$SCRIPT" wlan0 up
check "no upstream: DHCP rule still present" has '-I ufw-user-input 1 -i wlan0 -p udp --dport 67'
check "no upstream: no forward insert" not_has '-I ufw-user-forward'
check "no upstream: no NAT insert" not_has '-t nat -I POSTROUTING'
check "no upstream: state has empty upstream" grep -qx "UPSTREAM_IFACE=" "$TMP/state/state"

# 6. UFW chains absent (UFW disabled): clean up state and do nothing else.
: >"$IPT_LOG"
export UFW_CHAINS=0
"$SCRIPT" wlan0 up
check "ufw unavailable: no inserts" not_has '-I '
check "ufw unavailable: state removed" test ! -e "$TMP/state/state"
unset UFW_CHAINS

# 7. Explicit --cleanup mode removes rules, state and the state directory.
: >"$IPT_LOG"
export DEFAULTS='default via 192.168.1.1 dev enp0s20f0u1 proto dhcp metric 100'
export DEVICES=$'wlan0:wifi:connected\nenp0s20f0u1:ethernet:connected'
"$SCRIPT" wlan0 up
grep -F ' -I ' "$IPT_LOG" | sed -E 's/ -I ([^ ]+) 1 / -D \1 /' >"$TMP/inserted_as_deletes"
: >"$IPT_LOG"
"$SCRIPT" --cleanup
grep -F ' -D ' "$IPT_LOG" >"$TMP/actual_deletes"
check "cleanup: forward rule deleted" has '-D ufw-user-forward -i wlan0 -o enp0s20f0u1 -s 10.42.0.0/24'
check "cleanup: NAT rule deleted" has '-t nat -D POSTROUTING -s 10.42.0.0/24 -o enp0s20f0u1'
check "cleanup: no inserts" not_has '-I '
check "cleanup: deletes match inserted rules" cmp -s "$TMP/inserted_as_deletes" "$TMP/actual_deletes"
check "cleanup: state directory removed" test ! -e "$TMP/state"

# 8. Invalid state: no rules deleted, state cleared, warning logged.
mkdir -p "$TMP/state"
cat >"$TMP/state/state" <<'EOF'
HOTSPOT_IFACE=wlan0
HOTSPOT_GATEWAY=not-an-ip
HOTSPOT_SUBNET=10.42.0.0/24
UPSTREAM_IFACE=enp0s20f0u1
EOF
: >"$IPT_LOG"
: >"$LOGGER_LOG"
"$SCRIPT" --cleanup
check "invalid state: no rules deleted" not_has '-D '
check "invalid state: state removed" test ! -e "$TMP/state"
check "invalid state: warning logged" logged 'state file is incomplete or invalid'

# 9. Legacy state format (printf %q quoting, UUID field): still cleaned up.
mkdir -p "$TMP/state"
cat >"$TMP/state/state" <<'EOF'
HOTSPOT_IFACE=wlan0
HOTSPOT_UUID=hotspot-uuid
HOTSPOT_GATEWAY=10.42.0.1
HOTSPOT_SUBNET=10.42.0.0/24
UPSTREAM_IFACE=''
EOF
: >"$IPT_LOG"
"$SCRIPT" --cleanup
check "legacy state: DHCP rule deleted" has '-D ufw-user-input -i wlan0 -p udp --dport 67'
check "legacy state: DNS UDP rule deleted" has '-D ufw-user-input -i wlan0 -d 10.42.0.1 -p udp --dport 53'
check "legacy state: DNS TCP rule deleted" has '-D ufw-user-input -i wlan0 -d 10.42.0.1 -p tcp --dport 53'
check "legacy state: no forward delete for empty upstream" not_has '-D ufw-user-forward'

# 10. iptables failure: warning names the chain, success not logged, non-zero exit.
: >"$IPT_LOG"
: >"$LOGGER_LOG"
export FAIL_MATCH='-I ufw-user-forward'
rc=0
"$SCRIPT" wlan0 up || rc=$?
unset FAIL_MATCH
check "failure: exits non-zero" test "$rc" -ne 0
check "failure: warning names chain" logged 'ufw-user-forward'
check "failure: rules installed not logged" not_logged 'rules installed'

# 11. Shared library: deployment facts and tagged-rule query.
# shellcheck source=hotspot-firewall-common.sh
. "$BASE/hotspot-firewall-common.sh"
check "library: tag is nm-hotspot-fw" test "$TAG" = "nm-hotspot-fw"
check "library: state dir honors override" test "$STATE_DIR" = "$TMP/state"

export IPT_S_INPUT=$'-A ufw-user-input -i wlan0 -p udp --dport 67 -m comment --comment nm-hotspot-fw -j ACCEPT\n-A ufw-user-input -s 1.2.3.4 -j ACCEPT'
export IPT_S_FORWARD='-A ufw-user-forward -i wlan0 -o enp1s0 -s 10.42.0.0/24 -m comment --comment nm-hotspot-fw -j ACCEPT'
export IPT_S_NAT=$'-A POSTROUTING -s 10.42.0.0/24 -o enp1s0 -m comment --comment nm-hotspot-fw -j MASQUERADE\n-A POSTROUTING -o docker0 -j MASQUERADE'
expected=$'-A ufw-user-input -i wlan0 -p udp --dport 67 -m comment --comment nm-hotspot-fw -j ACCEPT\n-A ufw-user-forward -i wlan0 -o enp1s0 -s 10.42.0.0/24 -m comment --comment nm-hotspot-fw -j ACCEPT\n-A POSTROUTING -s 10.42.0.0/24 -o enp1s0 -m comment --comment nm-hotspot-fw -j MASQUERADE'
check "library: query returns only tagged rules in chain order" test "$(list_tagged_rules)" = "$expected"

export IPT_S_INPUT='-A ufw-user-input -s 1.2.3.4 -j ACCEPT'
export IPT_S_FORWARD=''
export IPT_S_NAT='-A POSTROUTING -o docker0 -j MASQUERADE'
check "library: query is empty when nothing is tagged" test -z "$(list_tagged_rules)"

export UFW_CHAINS=0
export IPT_S_INPUT='-A ufw-user-input -m comment --comment nm-hotspot-fw -j ACCEPT'
export IPT_S_NAT='-A POSTROUTING -m comment --comment nm-hotspot-fw -j MASQUERADE'
rc=0
got=$(list_tagged_rules) || rc=$?
unset UFW_CHAINS
check "library: failed chain probe is silent, other chains still listed" test "$rc" -eq 0 -a "$got" = '-A POSTROUTING -m comment --comment nm-hotspot-fw -j MASQUERADE'

# 12. Missing sibling library: fail before touching iptables or logs.
copy_dispatcher "$TMP/missing-lib"
reset_logs
missing_err="$TMP/missing-lib.stderr"
: >"$missing_err"
rc=0
"$TMP/missing-lib/90-hotspot-firewall" wlan0 up 2>"$missing_err" || rc=$?
check "missing library: exits 1" test "$rc" -eq 1
check "missing library: stderr names missing library" grep -Fq "ERROR: shared library is missing or unreadable: $TMP/missing-lib/hotspot-firewall-common.sh" "$missing_err"
check "missing library: no iptables calls" test ! -s "$IPT_LOG"
check "missing library: no logger calls" test ! -s "$LOGGER_LOG"

# 13. Installed layout: load the sibling library from the dispatcher directory,
# independent of the caller's current working directory.
copy_dispatcher "$TMP/installed" 1
mkdir -p "$TMP/elsewhere"
reset_logs
(cd "$TMP/elsewhere" && "$TMP/installed/90-hotspot-firewall" wlan0 up)
check "installed layout: rules installed from other cwd" has '-I ufw-user-input 1 -i wlan0 -p udp --dport 67'

if [ "${DEBUG:-0}" = 1 ]; then
    echo "--- state ---"
    cat "$TMP/state/state" 2>/dev/null || true
    echo "--- iptables log ---"
    cat "$IPT_LOG"
fi

echo
echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
