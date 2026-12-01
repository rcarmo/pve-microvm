#!/bin/bash
# Shared preflight and per-invocation identity for VM creation tools.

pve_microvm_require_free_id() {
    local vmid=$1
    [[ $vmid =~ ^[0-9]+$ ]] || { printf 'Invalid VM ID: %s\n' "$vmid" >&2; return 1; }
    # Cluster-wide, including containers and guests on other nodes. A lookup
    # failure is not evidence that an ID is free. Create/clone still reserves it.
    pvesh get /cluster/nextid --vmid "$vmid" --output-format json >/dev/null
}

pve_microvm_run_name() {
    local token
    token=$(od -An -N16 -tx1 /dev/urandom | tr -d '[:space:]') || return 1
    [[ $token =~ ^[0-9a-f]{32}$ ]] || return 1
    printf 'microvm-%s-%s\n' "$1" "$token"
}

pve_microvm_dispose_vm() {
    perl "${BASH_SOURCE[0]%/*}/dispose-vm.pl" "$@"
}
