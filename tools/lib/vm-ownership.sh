#!/bin/bash
# VM ownership checks shared by the pve-microvm tools.
#
# Every creation path tags the VM it creates with `microvm`. That tag is the
# ownership marker: tools may stop and destroy a VM only when the tag is
# present. A VM without it belongs to something else - a customer guest, a
# backup restore, a hand-made template - and must never be purged, stopped or
# silently reused because somebody picked its VMID.
#
# Functions return 0 (true) or 1 (false); they never exit.

pve_microvm_vm_exists() {
    local vmid=${1:?vmid required}
    qm config "$vmid" >/dev/null 2>&1
}

pve_microvm_vm_tags() {
    local vmid=${1:?vmid required}
    qm config "$vmid" 2>/dev/null \
        | awk -F': ' '/^tags:/ { print $2; exit }'
}

pve_microvm_vm_has_tag() {
    local vmid=${1:?vmid required} tag=${2:?tag required} tags
    tags=$(pve_microvm_vm_tags "$vmid") || return 1
    case ",$tags," in
        *",$tag,"*) return 0 ;;
    esac
    return 1
}

# True when this project created the VM (it carries the ownership tag).
pve_microvm_vm_owned() {
    local vmid=${1:?vmid required}
    pve_microvm_vm_exists "$vmid" || return 1
    pve_microvm_vm_has_tag "$vmid" microvm
}

pve_microvm_vm_is_template() {
    local vmid=${1:?vmid required}
    qm config "$vmid" 2>/dev/null | grep -qx 'template: 1'
}

pve_microvm_vm_is_stopped() {
    local vmid=${1:?vmid required}
    [ "$(qm status "$vmid" 2>/dev/null)" = "status: stopped" ]
}

# Succeeds for a free VMID or for an owned, non-template VM that the caller may
# replace. Any other existing VM is refused with an explanation on stderr.
pve_microvm_require_reusable() {
    local vmid=${1:?vmid required} action=${2:-reuse}

    pve_microvm_vm_exists "$vmid" || return 0

    if ! pve_microvm_vm_owned "$vmid"; then
        echo "refusing to $action VM $vmid: it exists and is not tagged 'microvm', so pve-microvm did not create it" >&2
        return 1
    fi
    if pve_microvm_vm_is_template "$vmid"; then
        echo "refusing to $action VM $vmid: it is a template, not a disposable VM" >&2
        return 1
    fi
    return 0
}
