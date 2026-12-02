#!/bin/bash
# Stage the Debian source/build tree beneath the project root, never in source.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck disable=SC1091
source "$ROOT/tools/pve-microvm-env.sh"
pve_microvm_env deb
REQUIRE_KERNEL=${REQUIRE_KERNEL:-0}

kernel_artifacts=(
    vmlinuz-microvm
    initrd-microvm
    kernel-config
)
if [ "$REQUIRE_KERNEL" = 1 ]; then
    for artifact in "${kernel_artifacts[@]}"; do
        if [ ! -s "$PVE_MICROVM_KERNEL_DIR/$artifact" ]; then
            echo "ERROR: required kernel artifact is missing or empty: $PVE_MICROVM_KERNEL_DIR/$artifact" >&2
            exit 1
        fi
    done
elif [ "$REQUIRE_KERNEL" != 0 ]; then
    echo "ERROR: REQUIRE_KERNEL must be 0 or 1" >&2
    exit 2
fi

mkdir -p "$PVE_MICROVM_BUILD_DIR/deb"
RUN=$(mktemp -d "$PVE_MICROVM_BUILD_DIR/deb/run.XXXXXX")
STAGE="$RUN/pve-microvm"
mkdir -p "$STAGE"
# No historical binaries, caches, Git state or prior Debian staging artifacts.
tar -C "$ROOT" --exclude='./.git' --exclude='./docs/evidence' --exclude='./debian/.debhelper' \
    --exclude='./debian/pve-microvm' --exclude='./debian/files' \
    --exclude='./debian/*.debhelper' --exclude='./debian/*.substvars' \
    --exclude='./debian/debhelper-build-stamp' --exclude='./kernel/vmlinuz-microvm' \
    --exclude='./kernel/initrd-microvm' -cf - . | tar -C "$STAGE" -xf -
cd "$STAGE"
dpkg-buildpackage -us -uc -b

deb=$(find "$RUN" -maxdepth 1 -type f -name 'pve-microvm_*.deb' -print -quit)
[ -n "$deb" ] || { echo 'ERROR: Debian package was not created' >&2; exit 1; }
if [ "$REQUIRE_KERNEL" = 1 ]; then
    contents=$(dpkg-deb -c "$deb")
    for path in \
        './usr/share/pve-microvm/vmlinuz' \
        './usr/share/pve-microvm/initrd' \
        './usr/share/pve-microvm/kernel/build.config'; do
        if ! grep -Fq "$path" <<< "$contents"; then
            echo "ERROR: required kernel payload is absent from package: $path" >&2
            exit 1
        fi
    done
fi
printf 'Debian output directory: %s\n' "$RUN"
