#!/bin/bash
# build-kernel.sh — build a minimal microvm kernel for pve-microvm
#
# Downloads the specified kernel source, applies the pve-microvm config
# (Firecracker base + PVE overlay), and produces a vmlinuz binary.
#
# Usage:
#   ./build-kernel.sh [--version VERSION] [--output /path/to/vmlinuz]
#
# Requirements: build-essential, flex, bison, libelf-dev, bc, libssl-dev, wget

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ORIG_DIR="$(pwd)"
ENV_HELPER="$SCRIPT_DIR/../tools/pve-microvm-env.sh"
[ -f "$ENV_HELPER" ] || ENV_HELPER="$SCRIPT_DIR/../pve-microvm-env.sh"
# shellcheck disable=SC1090
source "$ENV_HELPER"
pve_microvm_env kernel
KERNEL_DIR=${PVE_MICROVM_KERNEL_DIR:-$PVE_MICROVM_BUILD_DIR/kernel}
mkdir -p "$KERNEL_DIR" "$PVE_MICROVM_CACHE_DIR/kernel"

DEFAULT_VERSION=$(cat "$SCRIPT_DIR/version")
DEFAULT_OUTPUT="$KERNEL_DIR/vmlinuz-microvm"

VERSION="$DEFAULT_VERSION"
OUTPUT=""

# Parse arguments
while [[ $# -gt 0 ]]; do
    case "$1" in
        --version)
            if [ "$#" -lt 2 ] || [ -z "${2:-}" ] || [[ "$2" == --* ]]; then
                echo "ERROR: --version requires a value" >&2
                exit 2
            fi
            VERSION="$2"
            shift 2
            ;;
        --output)
            if [ "$#" -lt 2 ] || [ -z "${2:-}" ] || [[ "$2" == --* ]]; then
                echo "ERROR: --output requires a value" >&2
                exit 2
            fi
            OUTPUT="$2"
            shift 2
            ;;
        -h|--help)
            echo "Usage: $0 [--version VERSION] [--output /path/to/vmlinuz]"
            exit 0
            ;;
        *)
            echo "ERROR: unknown argument: $1" >&2
            exit 2
            ;;
    esac
done

if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; then
    echo "ERROR: invalid kernel version '$VERSION' (expected MAJOR.MINOR or MAJOR.MINOR.PATCH)" >&2
    exit 2
fi

# Resolve and contain the output path. Reject symlinked parent components so a
# later copy cannot escape the project build tree.
if [ -z "$OUTPUT" ]; then
    OUTPUT="$DEFAULT_OUTPUT"
elif [[ "$OUTPUT" != /* ]]; then
    OUTPUT="${ORIG_DIR}/${OUTPUT}"
fi
RAW_OUTPUT_PARENT=$(dirname "$OUTPUT")
[ -d "$RAW_OUTPUT_PARENT" ] || { echo 'Kernel output parent directory does not exist' >&2; exit 1; }
component="$RAW_OUTPUT_PARENT"
while :; do
    [ ! -L "$component" ] || { echo 'Kernel output parent contains a symlink component' >&2; exit 1; }
    [ "$component" != / ] || break
    component=$(dirname "$component")
done
OUTPUT=$(realpath -m "$OUTPUT")
OUTPUT_PARENT=$(dirname "$OUTPUT")
BUILD_ROOT=$(realpath "$PVE_MICROVM_BUILD_DIR")
CANONICAL_OUTPUT_PARENT=$(realpath "$OUTPUT_PARENT")
[[ "$CANONICAL_OUTPUT_PARENT" = "$BUILD_ROOT/"* ]] || {
    echo 'Kernel output must be strictly below the project build directory' >&2
    exit 1
}

MAJOR=$(echo "$VERSION" | cut -d. -f1)
BUILD_DIR=$(mktemp -d "$PVE_MICROVM_BUILD_DIR/kernel-work.XXXXXX")
MOD_DIR=""; INITRD_DIR=""; DOWNLOAD_TMP=""
cleanup() {
    [ -z "$DOWNLOAD_TMP" ] || rm -f -- "$DOWNLOAD_TMP"
    [ -z "$MOD_DIR" ] || rm -rf -- "$MOD_DIR"
    [ -z "$INITRD_DIR" ] || rm -rf -- "$INITRD_DIR"
    [ -z "$BUILD_DIR" ] || rm -rf -- "$BUILD_DIR"
}
trap cleanup EXIT

echo "=== pve-microvm kernel builder ==="
echo "Kernel version: $VERSION"
echo "Output:         $OUTPUT"
echo ""

# Validate build tools and the static BusyBox used in the initrd before any
# download, extraction or kernel compilation starts.
for tool in make gcc flex bison bc; do
    command -v "$tool" >/dev/null 2>&1 || {
        echo "ERROR: missing build tool: $tool"
        echo "Install with: apt install build-essential flex bison libelf-dev bc libssl-dev"
        exit 1
    }
done

BUSYBOX=""
if [ -f /usr/bin/busybox-static ]; then
    BUSYBOX=/usr/bin/busybox-static
elif BUSYBOX_PATH="$(command -v busybox 2>/dev/null || true)"; [ -n "$BUSYBOX_PATH" ]; then
    BUSYBOX="$BUSYBOX_PATH"
fi
if [ -z "$BUSYBOX" ] || [ ! -x "$BUSYBOX" ] || \
   ! file -L "$BUSYBOX" | grep -Eq 'statically linked|static-pie linked'; then
    echo "ERROR: a statically linked BusyBox is required; run: apt install busybox-static" >&2
    exit 1
fi
BUSYBOX_APPLETS=$("$BUSYBOX" --list)
for applet in sh mount umount switch_root findfs; do
    if ! grep -Fxq "$applet" <<< "$BUSYBOX_APPLETS"; then
        echo "ERROR: BusyBox is missing required applet: $applet" >&2
        exit 1
    fi
done

# Create build directory
mkdir -p "$BUILD_DIR"
cd "$BUILD_DIR"

# Download kernel source
TARBALL="$PVE_MICROVM_CACHE_DIR/kernel/linux-${VERSION}.tar.xz"
if [ ! -f "$TARBALL" ]; then
    echo "Downloading kernel ${VERSION}..."
    DOWNLOAD_TMP="$TARBALL.tmp.$$"
    rm -f -- "$DOWNLOAD_TMP"
    if ! wget -q --show-progress \
        "https://cdn.kernel.org/pub/linux/kernel/v${MAJOR}.x/linux-${VERSION}.tar.xz" \
        -O "$DOWNLOAD_TMP"; then
        rm -f -- "$DOWNLOAD_TMP"
        DOWNLOAD_TMP=""
        echo "ERROR: failed to download kernel $VERSION" >&2
        exit 1
    fi
    mv -f -- "$DOWNLOAD_TMP" "$TARBALL"
    DOWNLOAD_TMP=""
fi

# Extract
SRCDIR="linux-${VERSION}"
if [ ! -d "$SRCDIR" ]; then
    echo "Extracting..."
    tar xf "$TARBALL"
fi

cd "$SRCDIR"

# Apply config: start from defconfig then merge our microvm config
echo "Applying config..."
echo "Cleaning build tree..."
make mrproper >/dev/null 2>&1
make defconfig >/dev/null 2>&1

# Merge our microvm-specific config on top of defconfig
if [ -f "${SCRIPT_DIR}/pve-microvm-6.12.config" ]; then
    scripts/kconfig/merge_config.sh -m .config "${SCRIPT_DIR}/pve-microvm-6.12.config" >/dev/null 2>&1 || {
        cat "${SCRIPT_DIR}/pve-microvm-6.12.config" >> .config
    }
fi

# Merge the PVE feature overlay (TUN/TAP, netfilter/nftables, cgroups, etc.).
# This used to be documented but not applied by the CI kernel build path, so
# features added only to the overlay never reached release kernels.
if [ -f "${SCRIPT_DIR}/pve-microvm-overlay.config" ]; then
    scripts/kconfig/merge_config.sh -m .config "${SCRIPT_DIR}/pve-microvm-overlay.config" >/dev/null 2>&1 || {
        cat "${SCRIPT_DIR}/pve-microvm-overlay.config" >> .config
    }
fi

# Resolve dependencies
make olddefconfig >/dev/null 2>&1
bash "$SCRIPT_DIR/check-landlock.sh" .config
bash "$SCRIPT_DIR/check-erofs.sh" .config
bash "$SCRIPT_DIR/check-network.sh" .config
bash "$SCRIPT_DIR/check-apparmor.sh" .config
cp .config "$KERNEL_DIR/kernel-config"

# Verify critical configs survived olddefconfig
echo "Verifying critical configs..."
for cfg in CONFIG_VIRTIO_NET CONFIG_VIRTIO_BALLOON CONFIG_VIRTIO_CONSOLE CONFIG_VIRTIO_BLK CONFIG_VIRTIO_MMIO CONFIG_MODULES CONFIG_NET CONFIG_NETDEVICES CONFIG_NET_FAILOVER CONFIG_FAILOVER CONFIG_ETHERNET CONFIG_VIRTIO_PCI CONFIG_PCI CONFIG_NET_CORE CONFIG_DIMLIB CONFIG_TUN CONFIG_NF_TABLES CONFIG_NFT_NAT CONFIG_NFT_MASQ CONFIG_IP_NF_NAT CONFIG_IP6_NF_NAT; do
    val=$(grep "^${cfg}=" .config 2>/dev/null || echo "${cfg} NOT SET")
    echo "  $val"
    case "$val" in
        "$cfg=y"|"$cfg=m") ;;
        *) echo "ERROR: required kernel option $cfg is missing" >&2; exit 1 ;;
    esac
done
echo "All virtio configs:"
grep '^CONFIG_VIRTIO' .config

# Build kernel + modules
NCPU=$(nproc)
echo "Building kernel with ${NCPU} CPUs..."
make -j"$NCPU" bzImage 2>&1 | tee "$PVE_MICROVM_RUN_DIR/bzimage.log" | tail -n 5
echo "Building modules..."
make -j"$NCPU" modules 2>&1 | tee "$PVE_MICROVM_RUN_DIR/modules.log" | tail -n 3

# Install modules to a temp dir
MOD_DIR=$(mktemp -d)
make modules_install INSTALL_MOD_PATH="$MOD_DIR" INSTALL_MOD_STRIP=1 2>&1 | tail -n 3

# Build minimal initramfs with just the virtio modules
echo "Building initramfs..."
INITRD_DIR=$(mktemp -d)
mkdir -p "$INITRD_DIR"/{bin,lib/modules,proc,sys,dev,mnt,tmp}

# Copy virtio modules
find "$MOD_DIR" -name 'virtio_net.ko*' -o -name 'virtio_balloon.ko*' -o -name 'virtio_console.ko*' \
  -o -name 'virtio_mmio.ko*' -o -name 'virtio_ring.ko*' -o -name 'virtio.ko*' \
  -o -name 'virtio_blk.ko*' \
  -o -name 'net_failover.ko*' -o -name 'failover.ko*' -o -name 'hw_random.ko*' \
  -o -name 'virtio_rng.ko*' | while read -r mod; do
    cp "$mod" "$INITRD_DIR/lib/modules/" 2>/dev/null
done
echo "  Modules: $(ls "$INITRD_DIR/lib/modules/" | wc -l) files, $(du -sh "$INITRD_DIR/lib/modules/" | cut -f1)"

# Create init script that loads modules then execs real init
cat > "$INITRD_DIR/init" <<'INITSCRIPT'
#!/bin/sh
export PATH=/bin
mount -t proc proc /proc
mount -t sysfs sys /sys
mount -t devtmpfs dev /dev

# Load virtio modules in dependency order
for mod in /lib/modules/virtio.ko* /lib/modules/virtio_ring.ko* \
           /lib/modules/virtio_mmio.ko* \
           /lib/modules/virtio_blk.ko* \
           /lib/modules/failover.ko* /lib/modules/net_failover.ko* \
           /lib/modules/virtio_net.ko* \
           /lib/modules/virtio_console.ko* \
           /lib/modules/virtio_balloon.ko* \
           /lib/modules/virtio_rng.ko*; do
    [ -f "$mod" ] && insmod "$mod" 2>/dev/null
done

# Parse the kernel command line. Explicit root selections fail closed; only
# an unspecified root is allowed to use the PCI/legacy device fallback.
ROOT_DEV=""
EXPLICIT_ROOT=0
INIT_BIN=/sbin/init
WAIT_ITERS=25
ROOT_VALUE=""
for param in $(cat /proc/cmdline); do
    case "$param" in
        rootwait)
            WAIT_ITERS=100
            ;;
        root=*)
            EXPLICIT_ROOT=1
            ROOT_VALUE=${param#root=}
            ;;
        init=/*)
            INIT_BIN=${param#init=}
            ;;
    esac
done

case "$ROOT_VALUE" in
    "")
        ;;
    LABEL=*)
        LABEL=${ROOT_VALUE#LABEL=}
        i=0
        while [ "$i" -lt "$WAIT_ITERS" ]; do
            ROOT_DEV=$(findfs LABEL="$LABEL" 2>/dev/null) && break
            for dev in /dev/vda /dev/vdb /dev/vdc /dev/vdd; do
                [ -b "$dev" ] || continue
                if command -v blkid >/dev/null 2>&1 && blkid "$dev" 2>/dev/null | grep -q "LABEL=\"$LABEL\""; then
                    ROOT_DEV="$dev"
                    break 2
                fi
            done
            sleep 0.2
            i=$((i + 1))
        done
        ;;
    /dev/*)
        ROOT_DEV="$ROOT_VALUE"
        i=0
        while [ "$i" -lt "$WAIT_ITERS" ]; do
            [ -b "$ROOT_DEV" ] && break
            sleep 0.2
            i=$((i + 1))
        done
        ;;
    *)
        echo "pve-microvm: unsupported explicit root: $ROOT_VALUE" >&2
        exec /bin/sh
        ;;
esac

if [ "$EXPLICIT_ROOT" -eq 0 ]; then
    for candidate in /dev/vda /dev/sda /dev/sda1; do
        i=0
        while [ "$i" -lt "$WAIT_ITERS" ]; do
            [ -b "$candidate" ] && break
            sleep 0.2
            i=$((i + 1))
        done
        if [ -b "$candidate" ]; then
            ROOT_DEV="$candidate"
            break
        fi
    done
fi

if [ -n "$ROOT_DEV" ] && [ -b "$ROOT_DEV" ]; then
    mount -t ext4 "$ROOT_DEV" /mnt 2>/dev/null || mount "$ROOT_DEV" /mnt 2>/dev/null
    if [ -x "/mnt${INIT_BIN}" ] || [ -L "/mnt${INIT_BIN}" ]; then
        mount -t devtmpfs devtmpfs /mnt/dev 2>/dev/null
        mkdir -p /mnt/dev/pts 2>/dev/null
        mount -t proc proc /mnt/proc 2>/dev/null
        mount -t sysfs sys /mnt/sys 2>/dev/null
        umount /proc 2>/dev/null
        umount /sys 2>/dev/null
        umount /dev 2>/dev/null
        exec switch_root /mnt "$INIT_BIN"
    fi
fi

# Fallback: drop to shell
echo "pve-microvm: root mount failed (tried $ROOT_DEV), dropping to shell"
exec /bin/sh
INITSCRIPT
chmod 755 "$INITRD_DIR/init"

# Copy the BusyBox binary validated during startup preflight.
cp "$BUSYBOX" "$INITRD_DIR/bin/busybox"
chmod 755 "$INITRD_DIR/bin/busybox"
for cmd in sh mount umount insmod modprobe switch_root sleep grep dmesg cat ls ip findfs; do
    ln -sf busybox "$INITRD_DIR/bin/$cmd"
done
if grep -Fxq blkid <<< "$BUSYBOX_APPLETS"; then
    ln -sf busybox "$INITRD_DIR/bin/blkid"
fi

# Create cpio initramfs
INITRD_OUT="${OUTPUT%.vmlinuz*}"
[ "$INITRD_OUT" = "$OUTPUT" ] && INITRD_OUT="$(dirname "$OUTPUT")"
INITRD_OUT="${INITRD_OUT}/initrd-microvm"

(cd "$INITRD_DIR" && find . | cpio -o -H newc 2>/dev/null | gzip -9) > "$INITRD_OUT"
INITRD_SIZE=$(du -sh "$INITRD_OUT" | cut -f1)
echo "  Initrd: $INITRD_OUT ($INITRD_SIZE)"

rm -rf "$MOD_DIR" "$INITRD_DIR"

# Copy kernel output
BZIMAGE="arch/x86/boot/bzImage"
if [ -f "$BZIMAGE" ]; then
    # Verify critical drivers are actually linked
    echo "Verifying built kernel symbols..."
    if [ -f vmlinux ]; then
        for sym in virtnet_probe virtblk_probe balloon_probe; do
            if nm vmlinux 2>/dev/null | grep -q "$sym"; then
                echo "  $sym: FOUND"
            else
                echo "  $sym: MISSING!"
            fi
        done
    fi
    # Also check object files
    echo "Driver objects:"
    for obj in drivers/net/virtio_net.o drivers/block/virtio_blk.o drivers/virtio/virtio_balloon.o; do
        if [ -f "$obj" ]; then
            echo "  $obj: $(stat -c%s "$obj") bytes"
        else
            echo "  $obj: NOT BUILT!"
        fi
    done

    cp "$BZIMAGE" "$OUTPUT"
    SIZE=$(du -sh "$OUTPUT" | cut -f1)
    echo ""
    echo "=== Build complete ==="
    echo "Kernel: $OUTPUT ($SIZE)"
    echo "Version: $VERSION"
    echo ""
    echo "Install to Proxmox node:"
    echo "  scp $OUTPUT root@pve-node:/usr/share/pve-microvm/vmlinuz"
else
    echo "ERROR: bzImage not found at $BZIMAGE"
    exit 1
fi
