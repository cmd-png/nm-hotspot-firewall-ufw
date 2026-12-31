#!/usr/bin/env bash
# Shared deployment facts and tagged-rule query for the hotspot firewall scripts.
# Sourced by the dispatcher and the install/uninstall scripts; not executed directly.

TAG="nm-hotspot-fw"
# shellcheck disable=SC2034 # used by the scripts that source this library
STATE_DIR="${NM_HOTSPOT_STATE_DIR:-/run/nm-hotspot-firewall}"

# Tables and chains that can hold tagged rules, in display order. An empty
# table name means the default filter table.
TAGGED_RULE_TABLES=("" "" "nat")
TAGGED_RULE_CHAINS=("ufw-user-input" "ufw-user-forward" "POSTROUTING")

# Print every live iptables rule carrying the tag, in display order:
# ufw-user-input, ufw-user-forward, then nat POSTROUTING. Empty output means
# none are present. Chain probe failures are silent.
list_tagged_rules() {
    local i
    local -a table
    local line
    for i in "${!TAGGED_RULE_CHAINS[@]}"; do
        table=()
        if [ -n "${TAGGED_RULE_TABLES[$i]}" ]; then
            table=(-t "${TAGGED_RULE_TABLES[$i]}")
        fi
        while IFS= read -r line; do
            if [[ "$line" == *"$TAG"* ]]; then
                printf '%s\n' "$line"
            fi
        done < <(iptables -w "${table[@]}" -S "${TAGGED_RULE_CHAINS[$i]}" 2>/dev/null)
    done
}
