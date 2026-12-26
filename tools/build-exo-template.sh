#!/bin/bash
# build-exo-template.sh — Create a minimal exo microvm template
#
# Builds a Debian trixie-slim image with exo[cpu] pre-installed.
# Models are stored on a separate volume (/models).
#
# Usage:
#   build-exo-template.sh --trust-image [--vmid 9020] [--storage local-lvm]
#   Package setup runs the Debian base image as host root. Use trusted sources.
#
# Requirements:
#   - pve-microvm installed
#   - Network access (pip, GitHub, PyPI)
#   - ~4 GB temp space for build
#
# Output:
#   - Template VMID with exo ready to run
#   - Separate models volume for shared model storage
set -euo pipefail

# Source-tree and installed tools share the same explicit host mapping.
ENV_HELPER="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/pve-microvm-env.sh"
[ -f "$ENV_HELPER" ] || ENV_HELPER=/usr/share/pve-microvm/pve-microvm-env.sh
# shellcheck source=tools/pve-microvm-env.sh
source "$ENV_HELPER"
source "${ENV_HELPER%/*}/lib/vm-safety.sh"
pve_microvm_env exo-template


VMID=9020
TRUST_IMAGE=0
STORAGE="local-lvm"
DISK_SIZE="2G"
NAME="microvm-exo-cpu"
TAGS="microvm,exo,inference"
KERNEL="/usr/share/pve-microvm/vmlinuz"
INITRD="/usr/share/pve-microvm/initrd"

log()  { echo "[exo-template] $*"; }
die()  { echo "[exo-template] ERROR: $*" >&2; exit 1; }

require_arg() {
    [[ -n ${2:-} && $2 != --* ]] || die "$1 requires a value"
}

while [ $# -gt 0 ]; do
    case "$1" in
        --trust-image) TRUST_IMAGE=1; shift ;;
        --vmid)   require_arg "$@"; VMID="$2"; shift 2 ;;
        --storage) require_arg "$@"; STORAGE="$2"; shift 2 ;;
        --name)   require_arg "$@"; NAME="$2"; shift 2 ;;
        *) die "Unknown option: $1" ;;
    esac
done

[ "$TRUST_IMAGE" -eq 1 ] || die "package setup executes image code as host root; use --trust-image only for a trusted base image"
[ -n "$STORAGE" ] || die "storage must not be empty"
pve_microvm_require_free_id "$VMID" || die "cannot confirm VM ID $VMID is free"
for tool in skopeo umoci mkfs.ext4 findmnt; do
    command -v "$tool" >/dev/null 2>&1 || die "required tool not found: $tool"
done
pve_microvm_validate_storage "$STORAGE" || die "storage '$STORAGE' cannot accept VM disks"

mkdir -p "$PVE_MICROVM_RUN_DIR"
WORKDIR=$(mktemp -d "$PVE_MICROVM_RUN_DIR/exo.XXXXXX")
R=""
trap 'pve_microvm_cleanup_workdir "$WORKDIR" "$R"' EXIT

log "Building exo CPU template"
log "  VMID:    $VMID"
log "  Storage: $STORAGE"

# ── Pull and unpack base image ───────────────────────────────────
log "Pulling debian:trixie-slim..."
skopeo copy docker://debian:trixie-slim "oci:$WORKDIR/oci:latest" >/dev/null 2>&1
umoci unpack --image "$WORKDIR/oci:latest" "$WORKDIR/bundle" >/dev/null 2>&1
R="$WORKDIR/bundle/rootfs"

# ── Prepare rootfs ───────────────────────────────────────────────
pve_microvm_prepare_rootfs_dirs "$R" \
    proc sys dev dev/pts run tmp var var/run etc etc/systemd \
    etc/systemd/system etc/systemd/network etc/ssh etc/ssh/sshd_config.d \
    etc/apt etc/apt/sources.list.d sbin usr usr/bin usr/sbin usr/local usr/local/bin models \
    || die "unsafe unpacked rootfs paths"

# ── Chroot: install exo ─────────────────────────────────────────
log "Installing packages + exo[cpu] in chroot..."
mount --bind /proc "$R/proc"
mount --bind /sys "$R/sys"
mount --bind /dev "$R/dev"
pve_microvm_ensure_resolv_conf "$R"

pve_microvm_chroot "$R" bash -c '
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

apt-get update -qq
apt-get install -y --no-install-recommends \
  python3 python3-venv python3-pip python3-dev \
  git curl ca-certificates build-essential \
  libopenblas-dev pkg-config \
  systemd systemd-sysv dbus \
  openssh-server qemu-guest-agent cloud-init e2fsprogs \
  isc-dhcp-client iproute2 sudo udev

# Install uv
curl -LsSf https://astral.sh/uv/install.sh | sh
export PATH="/root/.local/bin:$PATH"

# Install exo in a venv
mkdir -p /opt/exo
cd /opt/exo
uv venv --python python3 .venv
. .venv/bin/activate
uv pip install "exo[cpu]"

# Verify
/opt/exo/.venv/bin/exo --help >/dev/null 2>&1 || { echo "exo install FAILED" >&2; exit 1; }
echo "exo installed OK"

# Enable services
systemctl enable serial-getty@ttyS0.service ssh qemu-guest-agent

cat > /etc/ssh/sshd_config.d/99-microvm-keyonly.conf << SSHEOF
PasswordAuthentication no
PermitRootLogin prohibit-password
SSHEOF

# Empty local serial password; SSH remains key-only.
sed -i "s|^root:[^:]*:|root::|" /etc/shadow

# Networking
systemctl enable systemd-networkd
mkdir -p /etc/systemd/network
cat > /etc/systemd/network/20-microvm-dhcp.network << NETEOF
[Match]
Name=eth* en*

[Network]
DHCP=yes
IPv6AcceptRA=yes
NETEOF

# fstab — root + models volume
cat > /etc/fstab << FSTABEOF
/dev/vda  /        ext4 errors=remount-ro 0 1
LABEL=exo-models /models ext4 defaults,nofail 0 2
FSTABEOF

echo "microvm-exo" > /etc/hostname
echo "127.0.0.1 localhost microvm-exo" > /etc/hosts

# HuggingFace cache → models volume
mkdir -p /models/huggingface /root/.cache
ln -sf /models/huggingface /root/.cache/huggingface

# Exo systemd service
cat > /etc/systemd/system/exo.service << SVCEOF
[Unit]
Description=exo distributed inference
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
WorkingDirectory=/opt/exo
Environment=PATH=/opt/exo/.venv/bin:/usr/bin:/bin
Environment=HF_HOME=/models/huggingface
Environment=EXO_HOME=/opt/exo
ExecStart=/opt/exo/.venv/bin/exo
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
SVCEOF
systemctl enable exo

# Cleanup
apt-get clean
rm -rf /var/lib/apt/lists/* /tmp/* /root/.cache/pip /root/.cache/uv
'

pve_microvm_configure_systemd_guest_agent "$R" || die "cannot configure guest agent"
pve_microvm_chroot "$R" systemctl enable qemu-guest-agent.service

pve_microvm_chroot "$R" /bin/sh -s < "${ENV_HELPER%/*}/lib/finish-debian-policy.sh"

umount "$R/dev" "$R/sys" "$R/proc" 2>/dev/null || true
pve_microvm_assert_no_mounts_under "$R" || die "rootfs still has mounted filesystems"

# ── Check size ───────────────────────────────────────────────────
log "Rootfs: $(du -sh "$R" | cut -f1)"

# ── Create ext4 disk ─────────────────────────────────────────────
log "Creating ${DISK_SIZE} disk..."
pve_microvm_assert_no_mounts_under "$R" || die "refusing to image rootfs with residual mounts"
RAW="$WORKDIR/disk.raw"
truncate -s "$DISK_SIZE" "$RAW"
mkfs.ext4 -F -L microvm-root -d "$R" "$RAW" >/dev/null 2>&1

# ── Create PVE VM ────────────────────────────────────────────────
log "Creating template VM $VMID..."
qm create "$VMID" \
  --machine microvm \
  --memory 4096 \
  --cores 2 \
  --name "$NAME" \
  --serial0 socket --vga serial0 \
  --agent 1 \
  --net0 virtio,bridge=vmbr0 \
  --tags "$TAGS" \
  --args "-kernel $KERNEL -initrd $INITRD -append \"console=ttyS0 root=/dev/vda rw quiet\"" 2>&1

log "Importing disk..."
VOLID=$(pve_microvm_import_disk "$VMID" "$STORAGE" "$RAW") || die "disk import failed"
pve_microvm_attach_disk "$VMID" scsi0 "$VOLID" || die "failed to attach imported disk $VOLID"
qm set "$VMID" --scsi1 "${STORAGE}:cloudinit,media=cdrom" 2>&1
qm set "$VMID" --ipconfig0 ip=dhcp --ciuser root 2>&1

log "Converting to template..."
qm template "$VMID" 2>&1

log ""
log "=== Template ready: $NAME (VMID $VMID) ==="
log ""
log "Usage:"
log ""
log "  # Clone"
log "  qm clone $VMID <vmid> --name exo-node --full"
log ""
log "  # Add models volume (create once, reuse across clones)"
log "  qm set <vmid> --scsi2 ${STORAGE}:<models-volume>"
log "  # Or create a new one:"
log "  # pvesm alloc ${STORAGE} <vmid> vm-<vmid>-models 32G"
log "  # mkfs.ext4 -L exo-models /dev/pve/vm-<vmid>-models"
log "  # qm set <vmid> --scsi2 ${STORAGE}:vm-<vmid>-models"
log ""
log "  # Start"
log "  qm set <vmid> --memory 8192 --cores 4"
log "  qm start <vmid>"
log ""
log "  # Inside the VM:"
log "  mount /models"
log "  systemctl start exo"
log "  # exo auto-discovers peers on the same network"
