# Installation

## From GitHub Release

Download the latest `.deb` from the [releases page](https://github.com/rcarmo/pve-microvm/releases):

```bash
# Download and install the latest release
curl -sLO $(curl -s https://api.github.com/repos/rcarmo/pve-microvm/releases/latest | grep browser_download_url | grep '.deb' | cut -d'"' -f4)
dpkg -i pve-microvm_*.deb
apt-get install -f   # resolve any missing dependencies
```

## From source

```bash
git clone https://github.com/rcarmo/pve-microvm.git
cd pve-microvm
make deb
# Use the exact output directory printed by make deb:
sudo dpkg -i <output-directory>/pve-microvm_*_all.deb
```

`make deb` builds a development host package without a bundled kernel by default. To bundle the kernel, run `make kernel` first, then build with `REQUIRE_KERNEL=1 make deb`. That mode requires non-empty `vmlinuz-microvm`, `initrd-microvm` and `kernel-config` artifacts and verifies that the package contains `vmlinuz`, `initrd` and `kernel/build.config`. Release CI uses this enforced mode.

## Manual (development)

```bash
make install DESTDIR=/
/usr/share/pve-microvm/pve-microvm-patch apply
```

## Verify

```bash
/usr/share/pve-microvm/pve-microvm-patch status
# Expected: applied (2026-04-18T...)

qm create 999 --machine microvm --memory 128 --name test-microvm
qm destroy 999
```

## Uninstall

```bash
apt remove pve-microvm
```

The `prerm` hook attempts to revert verified patches. It fails closed when current upstream files or backups do not match the SHA-256 manifests recorded at patch time. This prevents old backups from replacing newer Proxmox files. Recover the upstream package state with:

```bash
apt-get install --reinstall qemu-server pve-manager
```

VM configurations and disks are not altered by patch rollback.

## Requirements

**Minimum: Proxmox VE 9.0+** (Debian Trixie). PVE 8.x is not supported.

| Component | Version | Tested | Notes |
|---|---|---|---|
| **Proxmox VE** | 9.0+ | 9.1.7, 9.1.9 | Debian Trixie based |
| **`qemu-server`** | 9.1.x | 9.1.6, 9.1.8 | Patched by this package |
| **`pve-qemu-kvm`** | 10.x | 10.1.2 | QEMU with microvm support |
| **`pve-ha-manager`** | 5.x | 5.1.3, 5.2.0 | HA relocate tested |
| **Host kernel** | 6.14+ | 6.17.13-2-pve, 6.17.13-3-pve | PVE 9 default |

### Tested profiles

The [hardware profile page](cluster-hardware.md) describes the low-power Atom x5-Z8350 2 GB boundary profile and the Core i7-12700 reference profile. Tested storage types are LVM-thin, ZFS, local directory, SMB/CIFS and Ceph/RBD; operation-specific results appear in dated validation notes.

### Dependencies

- `skopeo` — OCI image pulling
- `umoci` — OCI image unpacking
- `qemu-utils` — disk conversion
- KVM — `/dev/kvm` available
