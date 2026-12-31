#!/usr/bin/env bash
# Mock-based regression test for 90-hotspot-firewall (no root required).
set -euo pipefail

BASE="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$BASE/90-hotspot-firewall"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin" "$TMP/state"

REAL_MV="$(command -v mv)"
export REAL_MV

cat >"$TMP/bin/logger" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${LOGGER_LOG:-/dev/null}"
EOF

cat >"$TMP/bin/ufw" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${UFW_LOG:-/dev/null}"
exit 0
EOF

cat >"$TMP/bin/journalctl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${JOURNAL_LOG:-/dev/null}"
exit 0
EOF

cat >"$TMP/bin/mv" <<'EOF'
#!/usr/bin/env bash
if [ -n "${MV_LOG:-}" ]; then
    printf 'mv %s\n' "$*" >>"$MV_LOG"
    if [ -n "${EXPECT_LIB_NEW:-}" ] &&
       [ -e "${EXPECT_LIB_NEW}" ] &&
       [ -e "${EXPECT_TARGET_NEW:-}" ]; then
        printf 'both-staged\n' >>"$MV_LOG"
    fi
fi
if [ -n "${MV_FAIL_MATCH:-}" ] && [[ "$*" == *"$MV_FAIL_MATCH"* ]]; then
    echo "mock mv failure" >&2
    exit 1
fi
exec "${REAL_MV:?}" "$@"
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
    *"-f RUNNING general"*)
        printf '%s\n' "${NM_RUNNING:-running}"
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
export UFW_LOG="$TMP/ufw.log"
export JOURNAL_LOG="$TMP/journal.log"
export MV_LOG=""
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
new_site() {
    local name="$1"
    SITE="$TMP/site-$name"
    rm -rf "$SITE"
    DISPATCHER_DIR="$SITE/etc/NetworkManager/dispatcher.d"
    mkdir -p "$DISPATCHER_DIR" "$SITE/state"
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

# 14. install.sh: custom dispatcher dir executes rootlessly and installs both files.
new_site "install-ok"
unset UFW_CHAINS IPT_S_INPUT IPT_S_FORWARD IPT_S_NAT FAIL_MATCH MV_FAIL_MATCH EXPECT_LIB_NEW EXPECT_TARGET_NEW MV_STAGE_CHECK
export NM_RUNNING=running
export ACTIVE_CONNS=""
export DEVICES=""
export DEFAULTS=""
: >"$IPT_LOG"
: >"$LOGGER_LOG"
: >"$UFW_LOG"
: >"$JOURNAL_LOG"
install_out="$TMP/install-ok.out"
NM_HOTSPOT_DISPATCHER_DIR="$DISPATCHER_DIR" NM_HOTSPOT_STATE_DIR="$SITE/state" "$BASE/install.sh" >"$install_out" 2>&1
check "install: dispatcher installed 755" test "$(stat -c '%a' "$DISPATCHER_DIR/90-hotspot-firewall")" = 755
check "install: shared library installed 644" test "$(stat -c '%a' "$DISPATCHER_DIR/hotspot-firewall-common.sh")" = 644
check "install: dispatcher content matches source" cmp -s "$BASE/90-hotspot-firewall" "$DISPATCHER_DIR/90-hotspot-firewall"
check "install: library content matches source" cmp -s "$BASE/hotspot-firewall-common.sh" "$DISPATCHER_DIR/hotspot-firewall-common.sh"
check "install: reports resolved target path" grep -Fq "Installed $DISPATCHER_DIR/90-hotspot-firewall" "$install_out"

# 15. install.sh: stage both files, publish library before dispatcher, reconcile.
new_site "install-order"
export MV_LOG="$TMP/mv-order.log"
export MV_STAGE_CHECK=1
export EXPECT_LIB_NEW="$DISPATCHER_DIR/hotspot-firewall-common.sh.new"
export EXPECT_TARGET_NEW="$DISPATCHER_DIR/90-hotspot-firewall.new"
: >"$MV_LOG"
: >"$IPT_LOG"
: >"$LOGGER_LOG"
: >"$JOURNAL_LOG"
export ACTIVE_CONNS=$'hotspot-uuid:802-11-wireless:wlan0\neth-uuid:802-3-ethernet:enp0s20f0u1'
export DEVICES=$'wlan0:wifi:connected\nenp0s20f0u1:ethernet:connected'
export DEFAULTS='default via 192.168.1.1 dev enp0s20f0u1 proto dhcp metric 100'
export IPT_S_INPUT='-A ufw-user-input -m comment --comment nm-hotspot-fw -j ACCEPT'
install_order_out="$TMP/install-order.out"
NM_HOTSPOT_DISPATCHER_DIR="$DISPATCHER_DIR" NM_HOTSPOT_STATE_DIR="$SITE/state" "$BASE/install.sh" >"$install_order_out" 2>&1
unset MV_STAGE_CHECK EXPECT_LIB_NEW EXPECT_TARGET_NEW
unset IPT_S_INPUT
export MV_LOG=""
order_expected="$TMP/mv-order.expected"
order_actual="$TMP/mv-order.actual"
grep -E '(\.new|both-staged)' "$TMP/mv-order.log" >"$order_actual"
printf 'mv -f %s.new %s\nboth-staged\nmv -f %s.new %s\n' \
    "$DISPATCHER_DIR/hotspot-firewall-common.sh" "$DISPATCHER_DIR/hotspot-firewall-common.sh" \
    "$DISPATCHER_DIR/90-hotspot-firewall" "$DISPATCHER_DIR/90-hotspot-firewall" >"$order_expected"
check "install: stages both .new files then publishes library before dispatcher" cmp -s "$order_expected" "$order_actual"
check "install: reconcile inserts hotspot rules" has '-I ufw-user-input 1 -i wlan0 -p udp --dport 67'
check "install: reconcile writes state file" test -f "$SITE/state/state"
check "install: prints tagged rules" grep -Fq -- '-A ufw-user-input -m comment --comment nm-hotspot-fw -j ACCEPT' "$install_order_out"
check "install: prints recent dispatcher log" grep -Fq -- '-t nm-hotspot-fw -n 5 --no-pager' "$JOURNAL_LOG"

# 16. install.sh: failure while publishing dispatcher leaves old file and .new.
new_site "install-mv-fail"
printf 'old dispatcher\n' >"$DISPATCHER_DIR/90-hotspot-firewall"
printf 'old library\n' >"$DISPATCHER_DIR/hotspot-firewall-common.sh"
chmod 755 "$DISPATCHER_DIR/90-hotspot-firewall"
chmod 644 "$DISPATCHER_DIR/hotspot-firewall-common.sh"
: >"$IPT_LOG"
install_fail_out="$TMP/install-fail.out"
rc=0
NM_HOTSPOT_DISPATCHER_DIR="$DISPATCHER_DIR" NM_HOTSPOT_STATE_DIR="$SITE/state" \
    MV_FAIL_MATCH="$DISPATCHER_DIR/90-hotspot-firewall" \
    "$BASE/install.sh" >"$install_fail_out" 2>&1 || rc=$?
check "install mid-publish failure: exits non-zero" test "$rc" -ne 0
check "install mid-publish failure: old dispatcher kept" grep -qx 'old dispatcher' "$DISPATCHER_DIR/90-hotspot-firewall"
check "install mid-publish failure: library already published" cmp -s "$BASE/hotspot-firewall-common.sh" "$DISPATCHER_DIR/hotspot-firewall-common.sh"
check "install mid-publish failure: dispatcher .new left for uninstall" test -f "$DISPATCHER_DIR/90-hotspot-firewall.new"
check "install mid-publish failure: library .new moved" test ! -e "$DISPATCHER_DIR/hotspot-firewall-common.sh.new"
check "install mid-publish failure: reconcile did not run" not_has '-I '

# 17. install.sh: preflight error paths.
new_site "install-no-dir"
rmdir "$DISPATCHER_DIR"
: >"$IPT_LOG"
: >"$LOGGER_LOG"
err="$TMP/install-no-dir.err"
rc=0
NM_HOTSPOT_DISPATCHER_DIR="$DISPATCHER_DIR" NM_HOTSPOT_STATE_DIR="$SITE/state" \
    "$BASE/install.sh" >/dev/null 2>"$err" || rc=$?
check "install missing dir: exits 1" test "$rc" -eq 1
check "install missing dir: stderr names resolved dir" grep -Fq "ERROR: $DISPATCHER_DIR does not exist. Is NetworkManager installed?" "$err"
check "install missing dir: no iptables calls" test ! -s "$IPT_LOG"

new_site "install-nm-stopped"
: >"$IPT_LOG"
err="$TMP/install-nm-stopped.err"
rc=0
NM_RUNNING=stopped NM_HOTSPOT_DISPATCHER_DIR="$DISPATCHER_DIR" NM_HOTSPOT_STATE_DIR="$SITE/state" \
    "$BASE/install.sh" >/dev/null 2>"$err" || rc=$?
check "install nm stopped: exits 1" test "$rc" -eq 1
check "install nm stopped: stderr explains" grep -Fq "ERROR: NetworkManager does not appear to be running." "$err"
check "install nm stopped: no files installed" test ! -e "$DISPATCHER_DIR/90-hotspot-firewall"

new_site "install-no-ufw"
: >"$IPT_LOG"
out="$TMP/install-no-ufw.out"
NM_HOTSPOT_DISPATCHER_DIR="$DISPATCHER_DIR" NM_HOTSPOT_STATE_DIR="$SITE/state" UFW_CHAINS=0 \
    "$BASE/install.sh" >"$out" 2>&1
check "install no ufw: warns and exits 0" grep -Fq "WARNING: UFW iptables chains were not found." "$out"
check "install no ufw: still installs dispatcher" test -x "$DISPATCHER_DIR/90-hotspot-firewall"
check "install no ufw: still installs library" test -f "$DISPATCHER_DIR/hotspot-firewall-common.sh"

new_site "install-missing-lib"
mkdir -p "$TMP/install-missing-lib"
cp "$BASE/install.sh" "$TMP/install-missing-lib/install.sh"
: >"$IPT_LOG"
: >"$LOGGER_LOG"
err="$TMP/install-missing-lib.err"
rc=0
NM_HOTSPOT_DISPATCHER_DIR="$DISPATCHER_DIR" NM_HOTSPOT_STATE_DIR="$SITE/state" \
    bash "$TMP/install-missing-lib/install.sh" >/dev/null 2>"$err" || rc=$?
check "install missing library: exits 1" test "$rc" -eq 1
check "install missing library: stderr names missing library" grep -Fq "ERROR: shared library is missing or unreadable: $TMP/install-missing-lib/hotspot-firewall-common.sh" "$err"
check "install missing library: no files installed" test ! -e "$DISPATCHER_DIR/90-hotspot-firewall"
check "install missing library: no iptables calls" test ! -s "$IPT_LOG"
check "install missing library: no logger calls" test ! -s "$LOGGER_LOG"

# 18. uninstall.sh: custom dispatcher dir executes rootlessly and cleans up.
new_site "uninstall-ok"
export CLEANUP_LOG="$TMP/uninstall-cleanup.log"
: >"$CLEANUP_LOG"
: >"$UFW_LOG"
cat >"$DISPATCHER_DIR/90-hotspot-firewall" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$CLEANUP_LOG"
EOF
chmod 755 "$DISPATCHER_DIR/90-hotspot-firewall"
printf 'library\n' >"$DISPATCHER_DIR/hotspot-firewall-common.sh"
printf 'stale target\n' >"$DISPATCHER_DIR/90-hotspot-firewall.new"
printf 'stale library\n' >"$DISPATCHER_DIR/hotspot-firewall-common.sh.new"
printf 'state\n' >"$SITE/state/state"
uninstall_out="$TMP/uninstall-ok.out"
NM_HOTSPOT_DISPATCHER_DIR="$DISPATCHER_DIR" NM_HOTSPOT_STATE_DIR="$SITE/state" \
    "$BASE/uninstall.sh" >"$uninstall_out" 2>&1
check "uninstall: reports resolved target path" grep -Fq "Removed $DISPATCHER_DIR/90-hotspot-firewall and dynamic hotspot firewall rules." "$uninstall_out"
check "uninstall: removes dispatcher and library" test ! -e "$DISPATCHER_DIR/90-hotspot-firewall" -a ! -e "$DISPATCHER_DIR/hotspot-firewall-common.sh"
check "uninstall: removes .new staging files" test ! -e "$DISPATCHER_DIR/90-hotspot-firewall.new" -a ! -e "$DISPATCHER_DIR/hotspot-firewall-common.sh.new"
check "uninstall: removes state dir" test ! -e "$SITE/state"
check "uninstall: executable dispatcher receives --cleanup" grep -Fqx -- '--cleanup' "$CLEANUP_LOG"
check "uninstall: reloads ufw when chains exist" grep -Fqx -- 'reload' "$UFW_LOG"

# 19. uninstall.sh: no UFW reload when its chains are missing.
new_site "uninstall-no-ufw"
: >"$UFW_LOG"
printf 'state\n' >"$SITE/state/state"
NM_HOTSPOT_DISPATCHER_DIR="$DISPATCHER_DIR" NM_HOTSPOT_STATE_DIR="$SITE/state" UFW_CHAINS=0 \
    "$BASE/uninstall.sh" >/dev/null 2>&1
check "uninstall no ufw: does not reload ufw" test ! -s "$UFW_LOG"
check "uninstall no ufw: still removes state dir" test ! -e "$SITE/state"

# 20. uninstall.sh: remaining tagged rules warn and exit non-zero.
new_site "uninstall-residual"
: >"$UFW_LOG"
printf 'library\n' >"$DISPATCHER_DIR/hotspot-firewall-common.sh"
export IPT_S_INPUT='-A ufw-user-input -m comment --comment nm-hotspot-fw -j ACCEPT'
err="$TMP/uninstall-residual.err"
rc=0
NM_HOTSPOT_DISPATCHER_DIR="$DISPATCHER_DIR" NM_HOTSPOT_STATE_DIR="$SITE/state" \
    "$BASE/uninstall.sh" >/dev/null 2>"$err" || rc=$?
unset IPT_S_INPUT
check "uninstall residual rules: exits 1" test "$rc" -eq 1
check "uninstall residual rules: stderr warns" grep -Fq "WARNING: tagged rules are still present; run 'sudo ufw reload' and check manually." "$err"
check "uninstall residual rules: reload was attempted" grep -Fqx -- 'reload' "$UFW_LOG"
check "uninstall residual rules: library still removed" test ! -e "$DISPATCHER_DIR/hotspot-firewall-common.sh"

# 21. uninstall.sh: missing sibling library fails before removing any fixture.
new_site "uninstall-missing-lib"
mkdir -p "$TMP/uninstall-missing-lib"
cp "$BASE/uninstall.sh" "$TMP/uninstall-missing-lib/uninstall.sh"
printf 'keep me\n' >"$DISPATCHER_DIR/90-hotspot-firewall"
printf 'state\n' >"$SITE/state/state"
: >"$UFW_LOG"
err="$TMP/uninstall-missing-lib.err"
rc=0
NM_HOTSPOT_DISPATCHER_DIR="$DISPATCHER_DIR" NM_HOTSPOT_STATE_DIR="$SITE/state" \
    bash "$TMP/uninstall-missing-lib/uninstall.sh" >/dev/null 2>"$err" || rc=$?
check "uninstall missing library: exits 1" test "$rc" -eq 1
check "uninstall missing library: stderr names missing library" grep -Fq "ERROR: shared library is missing or unreadable: $TMP/uninstall-missing-lib/hotspot-firewall-common.sh" "$err"
check "uninstall missing library: fixture untouched" grep -qx 'keep me' "$DISPATCHER_DIR/90-hotspot-firewall"
check "uninstall missing library: state dir untouched" test -f "$SITE/state/state"
check "uninstall missing library: no ufw reload" test ! -s "$UFW_LOG"

# 22. Default path still requires root (only observable as non-root).
if [ "${EUID:-$(id -u)}" -ne 0 ]; then
    err="$TMP/default-install-root.err"
    rc=0
    env -u NM_HOTSPOT_DISPATCHER_DIR "$BASE/install.sh" >/dev/null 2>"$err" || rc=$?
    check "default install: requires root" test "$rc" -eq 1
    check "default install: root message unchanged" grep -Fq "This installer must be run as root: sudo $BASE/install.sh" "$err"

    err="$TMP/empty-install-root.err"
    rc=0
    NM_HOTSPOT_DISPATCHER_DIR="" "$BASE/install.sh" >/dev/null 2>"$err" || rc=$?
    check "empty install override: treated as unset" test "$rc" -eq 1
    check "empty install override: root message" grep -Fq "This installer must be run as root: sudo $BASE/install.sh" "$err"

    err="$TMP/default-uninstall-root.err"
    rc=0
    env -u NM_HOTSPOT_DISPATCHER_DIR "$BASE/uninstall.sh" >/dev/null 2>"$err" || rc=$?
    check "default uninstall: requires root" test "$rc" -eq 1
    check "default uninstall: root message unchanged" grep -Fq "This uninstaller must be run as root: sudo $BASE/uninstall.sh" "$err"
else
    echo "SKIP: default-path root check (running as root)"
fi

if [ "${DEBUG:-0}" = 1 ]; then
    echo "--- state ---"
    cat "$TMP/state/state" 2>/dev/null || true
    echo "--- iptables log ---"
    cat "$IPT_LOG"
fi

echo
echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
