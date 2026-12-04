#!/bin/bash
# Shared preflight and per-invocation identity for VM creation tools.

pve_microvm_validate_vmid() {
    [[ ${1:-} =~ ^[1-9][0-9]{2,8}$ ]] || {
        printf 'Invalid VM ID: %s (expected 100..999999999)\n' "${1:-}" >&2
        return 1
    }
}

pve_microvm_require_free_id() {
    local vmid=$1
    pve_microvm_validate_vmid "$vmid" || return 1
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

pve_microvm_validate_storage() {
    local store=${1:-}
    [ -n "$store" ] || { printf 'storage must not be empty\n' >&2; return 1; }
    perl - "$store" <<'STORAGECHECK'
use strict;
use warnings;
use PVE::Storage;
my $store = shift;
my $cfg = PVE::Storage::config();
my $scfg = PVE::Storage::storage_check_enabled($cfg, $store);
die "storage '$store' does not support VM disk images\n" unless $scfg->{content}->{images};
my $info = PVE::Storage::storage_info($cfg, 'images', $store)->{$store};
die "storage '$store' is not active on this node\n" unless $info && $info->{enabled} && $info->{active};
STORAGECHECK
}

pve_microvm_verify_imported_disk() {
    local store=$1 vmid=$2 volid=$3
    perl - "$store" "$vmid" "$volid" <<'IMPORTCHECK'
use strict;
use warnings;
use PVE::Storage;
my ($store, $vmid, $volid) = @ARGV;
my $cfg = PVE::Storage::config();
my ($sid) = PVE::Storage::parse_volume_id($volid);
die "imported volume is on unexpected storage\n" unless $sid eq $store;
my ($type, undef, $owner, undef, undef, undef, $format) = PVE::Storage::parse_volname($cfg, $volid);
my $is_vm_disk = defined($type) && ($type eq 'vm-vol' || $type eq 'images');
die "imported volume is not a disk owned by this VM\n" unless $is_vm_disk && defined($owner) && $owner == $vmid;
my $scfg = PVE::Storage::storage_config($cfg, $sid);
# qm importdisk deactivates the volume. LVM qcow2 size lookup needs a
# device to read the qcow2 metadata, while raw LVM uses LV metadata.
my $path = $scfg->{type} eq 'lvm' && ($format // '') eq 'qcow2'
    ? PVE::Storage::path($cfg, $volid) : undef;
my $needs_activation = defined($path) && !-b $path;
my $activated;
my $verified = eval {
    if ($needs_activation) {
        PVE::Storage::activate_volumes($cfg, [$volid]);
        $activated = 1;
    }
    my $size = PVE::Storage::volume_size_info($cfg, $volid);
    die "imported backing volume is missing or empty\n" unless defined($size) && $size > 0;
    1;
};
my $verify_error = $@;
if ($activated || ($needs_activation && -b $path)) {
    my $deactivated = eval { PVE::Storage::deactivate_volumes($cfg, [$volid]); 1 };
    die $verify_error . $@ unless $deactivated;
}
die $verify_error unless $verified;
IMPORTCHECK
}

pve_microvm_import_disk() {
    local vmid=${1:-} store=${2:-} image=${3:-} before after output volid
    pve_microvm_validate_vmid "$vmid" || return 1
    pve_microvm_validate_storage "$store" || return 1
    [ -n "$image" ] || { printf 'disk image path must not be empty\n' >&2; return 1; }
    shift 3
    before=$(qm config "$vmid") || return 1
    if ! output=$(qm importdisk "$vmid" "$image" "$store" "$@" 2>&1); then
        printf '%s\n' "$output" >&2
        return 1
    fi
    after=$(qm config "$vmid") || return 1
    if ! volid=$(python3 -S -c '
import re, sys
before, after = sys.argv[1:]
def unused(text):
    return {m[1]: m[2].split(",", 1)[0] for line in text.splitlines()
            if (m := re.fullmatch(r"(unused[0-9]+): (.+)", line))}
old, new = unused(before), unused(after)
if any(new.get(key) != value for key, value in old.items()):
    sys.exit("disk import changed a pre-existing unused volume")
added = [value for key, value in new.items() if key not in old]
if len(added) != 1:
    sys.exit("disk import did not register exactly one new unused volume")
print(added[0])
' "$before" "$after"); then
        printf '%s\n' "$output" >&2
        return 1
    fi
    pve_microvm_verify_imported_disk "$store" "$vmid" "$volid" || return 1
    export PVE_MICROVM_IMPORTED_VOLID=$volid
    printf '%s\n' "$volid"
}

pve_microvm_attach_disk() {
    local vmid=${1:-} device=${2:-} volid=${3:-} config
    pve_microvm_validate_vmid "$vmid" || return 1
    [ -n "$device" ] && [ -n "$volid" ] || return 1
    shift 3
    qm set "$vmid" "--$device" "$volid" "$@" || return 1
    config=$(qm config "$vmid") || return 1
    printf '%s\n' "$config" | awk -v device="$device" -v volume="$volid" '
        $1 == device ":" { split($2, parts, ","); if (parts[1] == volume) found=1 }
        END { exit !found }
    '
}

pve_microvm_assert_no_mounts_under() {
    local dir=${1:-} mount_targets matcher_status
    [ -n "$dir" ] || return 2
    if ! mount_targets=$(findmnt -rn -o TARGET); then
        printf 'cannot inspect mounts below %s\n' "$dir" >&2
        return 2
    fi
    if python3 -S -c '
import os, re, sys
root = os.fsencode(sys.argv[1]).rstrip(b"/") or b"/"
targets = os.fsencode(sys.argv[2])
def decode(raw):
    return re.sub(rb"\\x([0-9A-Fa-f]{2})", lambda m: bytes([int(m.group(1), 16)]), raw)
for raw in targets.splitlines():
    target = decode(raw)
    if target == root or (root != b"/" and target.startswith(root + b"/")):
        sys.exit(0)
sys.exit(1)
' "$dir" "$mount_targets"; then
        printf 'mounts remain below %s\n' "$dir" >&2
        return 1
    else
        matcher_status=$?
        [ "$matcher_status" -eq 1 ] || {
            printf 'cannot determine whether mounts remain below %s\n' "$dir" >&2
            return 2
        }
    fi
}

pve_microvm_cleanup_workdir() {
    local workdir=${1:-} rootfs=${2:-} mount_targets matcher_status
    [ -n "$workdir" ] || return 1
    if [ -n "$rootfs" ]; then
        umount "$rootfs/dev/pts" 2>/dev/null || true
        umount "$rootfs/dev" 2>/dev/null || true
        umount "$rootfs/sys" 2>/dev/null || true
        umount "$rootfs/proc" 2>/dev/null || true
    fi
    if ! mount_targets=$(findmnt -rn -o TARGET); then
        printf 'cannot inspect mounts; preserving %s\n' "$workdir" >&2
        return 0
    fi
    if python3 -S -c '
import os, re, sys
root = os.fsencode(sys.argv[1]).rstrip(b"/") or b"/"
targets = os.fsencode(sys.argv[2])
def decode(raw):
    return re.sub(rb"\\x([0-9A-Fa-f]{2})", lambda m: bytes([int(m.group(1), 16)]), raw)
for raw in targets.splitlines():
    target = decode(raw)
    if target == root or (root != b"/" and target.startswith(root + b"/")):
        sys.exit(0)
sys.exit(1)
' "$workdir" "$mount_targets"; then
        printf 'mounts remain below %s; preserving build directory\n' "$workdir" >&2
        return 0
    else
        matcher_status=$?
        if [ "$matcher_status" -ne 1 ]; then
            printf 'cannot verify mounts; preserving %s\n' "$workdir" >&2
            return 0
        fi
    fi
    rm -rf -- "$workdir"
}

pve_microvm_prepare_rootfs_dirs() {
    local rootfs=${1:-}
    shift || true
    [ -n "$rootfs" ] || return 1
    python3 -S - "$rootfs" "$@" <<'PY'
import os, stat, sys
root, *relative = sys.argv[1:]

def resolve_in_root(canon_root, rel_parts, create_missing=False):
    queue = list(rel_parts)
    resolved_segs = []
    hops = 0
    max_hops = 40
    while queue:
        seg = queue.pop(0)
        if seg in ("", "."):
            continue
        if seg == "..":
            if not resolved_segs:
                raise OSError("path escapes rootfs via ..")
            resolved_segs.pop()
            continue
        full = os.path.join(canon_root, *resolved_segs, seg)
        try:
            info = os.lstat(full)
        except FileNotFoundError:
            if not create_missing:
                raise OSError(f"missing parent directory: {seg}")
            os.mkdir(full, 0o755)
            resolved_segs.append(seg)
            continue
        if stat.S_ISLNK(info.st_mode):
            hops += 1
            if hops > max_hops:
                raise OSError("too many symlink levels")
            target = os.readlink(full)
            if target.startswith("/"):
                resolved_segs = []
                queue = [part for part in target.lstrip("/").split("/") if part] + queue
            else:
                queue = target.split("/") + queue
        elif stat.S_ISDIR(info.st_mode):
            resolved_segs.append(seg)
        else:
            raise OSError(f"non-directory component: {seg}")
    real = os.path.realpath(os.path.join(canon_root, *resolved_segs))
    if os.path.commonpath([canon_root, real]) != canon_root:
        raise OSError("resolved path escapes rootfs")
    return os.path.join(canon_root, *resolved_segs)

try:
    root_stat = os.lstat(root)
    if not stat.S_ISDIR(root_stat.st_mode) or stat.S_ISLNK(root_stat.st_mode):
        raise OSError(f"rootfs is not a real directory: {root}")
    canon_root = os.path.realpath(root)
    for rel in relative:
        parts = rel.split("/")
        if not rel or os.path.isabs(rel) or ".." in parts:
            raise OSError(f"invalid rootfs-relative directory: {rel!r}")
        resolve_in_root(canon_root, parts, create_missing=True)
except (OSError, ValueError) as exc:
    print(f"unsafe rootfs directory: {exc}", file=sys.stderr)
    sys.exit(1)
PY
}

pve_microvm_assert_rootfs_file_target() {
    local rootfs=${1:-} rel=${2:-}
    [ -n "$rootfs" ] && [ -n "$rel" ] || return 1
    python3 -S - "$rootfs" "$rel" <<'PY'
import os, stat, sys
root, rel = sys.argv[1:]

def resolve_in_root(canon_root, rel_parts, create_missing=False):
    queue = list(rel_parts)
    resolved_segs = []
    hops = 0
    max_hops = 40
    while queue:
        seg = queue.pop(0)
        if seg in ("", "."):
            continue
        if seg == "..":
            if not resolved_segs:
                raise OSError("path escapes rootfs via ..")
            resolved_segs.pop()
            continue
        full = os.path.join(canon_root, *resolved_segs, seg)
        try:
            info = os.lstat(full)
        except FileNotFoundError:
            if not create_missing:
                raise OSError(f"missing parent directory: {seg}")
            os.mkdir(full, 0o755)
            resolved_segs.append(seg)
            continue
        if stat.S_ISLNK(info.st_mode):
            hops += 1
            if hops > max_hops:
                raise OSError("too many symlink levels")
            target = os.readlink(full)
            if target.startswith("/"):
                resolved_segs = []
                queue = [part for part in target.lstrip("/").split("/") if part] + queue
            else:
                queue = target.split("/") + queue
        elif stat.S_ISDIR(info.st_mode):
            resolved_segs.append(seg)
        else:
            raise OSError(f"non-directory component: {seg}")
    real = os.path.realpath(os.path.join(canon_root, *resolved_segs))
    if os.path.commonpath([canon_root, real]) != canon_root:
        raise OSError("resolved path escapes rootfs")
    return os.path.join(canon_root, *resolved_segs)

try:
    parts = rel.split("/")
    if not rel or os.path.isabs(rel) or ".." in parts or not parts[-1]:
        raise OSError("invalid rootfs-relative file")
    root_stat = os.lstat(root)
    if not stat.S_ISDIR(root_stat.st_mode) or stat.S_ISLNK(root_stat.st_mode):
        raise OSError(f"rootfs is not a real directory: {root}")
    canon_root = os.path.realpath(root)
    parent_full = resolve_in_root(canon_root, parts[:-1], create_missing=False)
    target_full = os.path.join(parent_full, parts[-1])
    try:
        info = os.lstat(target_full)
    except FileNotFoundError:
        pass
    else:
        if stat.S_ISLNK(info.st_mode):
            raise OSError(f"refusing symlink target: {rel}")
        if stat.S_ISDIR(info.st_mode):
            raise OSError(f"refusing directory target: {rel}")
except (OSError, ValueError) as exc:
    print(f"unsafe rootfs file target: {exc}", file=sys.stderr)
    sys.exit(1)
PY
}

pve_microvm_ensure_runtime_dir() {
    local dir=${1:-}
    [ -n "$dir" ] || return 1
    [ ! -L "$dir" ] || { printf 'refusing symlink runtime directory: %s\n' "$dir" >&2; return 1; }
    if [ ! -e "$dir" ]; then
        (umask 077; mkdir -p "$dir" && chmod 0700 "$dir") || return 1
    fi
    [ -d "$dir" ] && [ ! -L "$dir" ] && [ -O "$dir" ] || {
        printf 'unsafe runtime directory: %s\n' "$dir" >&2; return 1;
    }
    if [ "$(stat -c '%a' "$dir")" != 700 ]; then
        chmod 0700 "$dir" || return 1
    fi
    [ "$(stat -c '%a' "$dir")" = 700 ] || {
        printf 'runtime directory must have mode 0700: %s\n' "$dir" >&2; return 1;
    }
}

pve_microvm_ensure_resolv_conf() {
    local rootfs=${1:-}
    [ -n "$rootfs" ] || return 1
    pve_microvm_prepare_rootfs_dirs "$rootfs" etc || return 1
    if [ -L "$rootfs/etc/resolv.conf" ] || [ ! -s "$rootfs/etc/resolv.conf" ]; then
        rm -f "$rootfs/etc/resolv.conf" || return 1
    fi
    pve_microvm_assert_rootfs_file_target "$rootfs" etc/resolv.conf || return 1
    if [ ! -s "$rootfs/etc/resolv.conf" ]; then
        if [ -s /etc/resolv.conf ]; then
            cp -L /etc/resolv.conf "$rootfs/etc/resolv.conf"
        else
            printf 'nameserver 1.1.1.1\n' > "$rootfs/etc/resolv.conf"
        fi
    fi
}

pve_microvm_configure_systemd_guest_agent() {
    local rootfs=${1:-} assets="${BASH_SOURCE[0]%/*}/.."
    [ -n "$rootfs" ] || return 1
    pve_microvm_prepare_rootfs_dirs "$rootfs" usr usr/sbin usr/bin usr/local usr/local/sbin || return 1
    if [ ! -x "$rootfs/usr/sbin/qemu-ga" ] && [ ! -x "$rootfs/usr/bin/qemu-ga" ]; then
        printf 'qemu-guest-agent is installed but qemu-ga was not found\n' >&2
        return 1
    fi
    pve_microvm_prepare_rootfs_dirs "$rootfs" etc etc/systemd etc/systemd/system || return 1
    pve_microvm_assert_rootfs_file_target "$rootfs" usr/local/sbin/microvm-guest-agent || return 1
    install -m 755 "$assets/microvm-guest-agent" "$rootfs/usr/local/sbin/microvm-guest-agent" || return 1
    if [ -e "$rootfs/etc/systemd/system/multi-user.target.wants" ] || [ -L "$rootfs/etc/systemd/system/multi-user.target.wants" ]; then
        [ ! -L "$rootfs/etc/systemd/system/multi-user.target.wants" ] || return 1
        rm -f "$rootfs/etc/systemd/system/multi-user.target.wants/microvm-agent.service" || return 1
    fi
    if [ -e "$rootfs/etc/systemd/system/qemu-guest-agent.service.d" ] || [ -L "$rootfs/etc/systemd/system/qemu-guest-agent.service.d" ]; then
        [ ! -L "$rootfs/etc/systemd/system/qemu-guest-agent.service.d" ] || return 1
        rm -rf "$rootfs/etc/systemd/system/qemu-guest-agent.service.d" || return 1
    fi
    rm -f "$rootfs/etc/systemd/system/microvm-agent.service" \
        "$rootfs/etc/systemd/system/qemu-guest-agent.service" || return 1
    pve_microvm_assert_rootfs_file_target "$rootfs" etc/systemd/system/qemu-guest-agent.service || return 1
    install -m 644 "$assets/microvm-guest-agent.service" "$rootfs/etc/systemd/system/qemu-guest-agent.service"
}

pve_microvm_verify_pid_cmdline() {
    local pid=${1:-} expected=${2:-} cmdline
    [[ $pid =~ ^[0-9]+$ ]] && [ -r "/proc/$pid/cmdline" ] && [ -n "$expected" ] || return 1
    cmdline=$(tr '\0' ' ' < "/proc/$pid/cmdline") || return 1
    [[ $cmdline == *"$expected"* ]]
}
