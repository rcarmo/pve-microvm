# Architecture

## How it works

```
qm create 900 --machine microvm ...
         │
         ▼
PVE::QemuServer::Machine (Machine.pm) [PATCHED]
  ─ regex accepts 'microvm'
  ─ machine_base_type() → 'microvm'
  ─ get_vm_machine() → 'microvm' (no +pve0 suffix)
         │
         ▼
PVE::QemuServer (QemuServer.pm) [PATCHED]
  ─ config_to_command() detects microvm
  ─ delegates to MicroVM module
         │
         ▼
PVE::QemuServer::MicroVM (MicroVM.pm) [NEW]
  ─ validates config
  ─ generates QEMU command with PCIe devices
         │
         ▼
/usr/bin/qemu-system-x86_64
  -M microvm,...,pcie=on,acpi=on
  -kernel vmlinuz -initrd initrd
  -device virtio-blk-pci-non-transitional
  -device virtio-net-pci-non-transitional
  -device virtio-serial-pci-non-transitional
  -device virtio-balloon-pci-non-transitional
  -device vhost-vsock-pci-non-transitional
```

## Boot flow

1. QEMU loads kernel + initrd directly (no BIOS/UEFI)
2. The kernel starts with the core virtio PCI block, network, console and balloon drivers built in (`=y`)
3. The initrd honours `root=`, `rootwait` and `init=`, then mounts the selected root filesystem
4. The initrd verifies the requested init and uses `switch_root` to hand off to it
5. Debian/Ubuntu `standard` and `full` templates configure `eth0` with systemd-networkd and may receive cloud-init data
6. The guest agent starts on `/dev/vport1p1`
7. The serial console is available through the VM's serial socket

## Device transport

microvm with `pcie=on` uses PCI non-transitional devices:

| Device | QEMU type | Guest sees |
|---|---|---|
| Block | `virtio-blk-pci-non-transitional` | `/dev/vda` |
| Network | `virtio-net-pci-non-transitional` | `eth0` |
| Serial/Agent | `virtio-serial-pci-non-transitional` | `/dev/vport1p1` |
| Balloon | `virtio-balloon-pci-non-transitional` | memory reporting |
| vsock | `vhost-vsock-pci-non-transitional` | `/dev/vsock` (CID=VMID+1000) |
| virtiofs | `vhost-user-fs-pci` | `mount -t virtiofs shared /mnt` |
| Console | ISA serial (`isa-serial=on`) | `/dev/ttyS0` |

The kernel's built-in virtio-console driver creates the direct guest-agent port
as `/dev/vport1p1`. Minimal root filesystems may not create the optional named
udev symlink under `/dev/virtio-ports/`, so generated systemd guests start the
single packaged agent service against the direct character device. The unit
waits for the port rather than binding to a udev-generated device unit.

## Storage support

The command builder supports PVE volume metadata used by the tested storage types below. Live testing has covered selected operations on these backends; this is not a claim that every PVE plugin operation has been exercised:

| Storage type | Path QEMU sees | Typical format |
|---|---|---|
| LVM / LVM-thin | `/dev/<vg>/vm-<vmid>-disk-0` | raw |
| ZFS | `/dev/zvol/<pool>/vm-<vmid>-disk-0` | raw |
| Ceph/RBD | `rbd:<pool>/vm-<vmid>-disk-0` | rbd |
| SMB/CIFS | `/mnt/pve/<store>/images/<vmid>/...` | qcow2/raw |
| Local dir | `/var/lib/vz/images/<vmid>/...` | qcow2/raw |

For PVE-managed volumes, the command builder obtains the format from
`PVE::Storage::parse_volname()`. This is required for file-backed linked clones:
the clone is a qcow2 overlay even when the VM configuration does not contain an
explicit `format=qcow2`. If PVE cannot identify the format, command generation
fails rather than passing the disk to QEMU as raw.

Drive order is deterministic. `scsi0` is emitted first and appears as
`/dev/vda`; an optional cloud-init disk at `scsi1` appears as `/dev/vdb`.
Adding cloud-init does not require changing `root=/dev/vda`.

## Patch management

```bash
pve-microvm-patch status   # check
pve-microvm-patch apply    # apply (done on install)
pve-microvm-patch revert   # revert (done on removal)
```

- Originals and patched copies are tracked with SHA-256 manifests
- Revert fails closed when an upstream file or backup does not match the recorded manifest
- Recover from a refused revert with `apt-get install --reinstall qemu-server pve-manager`
- The dpkg trigger reapplies supported patches after `qemu-server` upgrades

## Web UI integration

The `pve-microvm.js` extension (injected into `index.html.tpl`):

- Adds `microvm` to the machine type dropdown
- Hides unsupported fields in create wizard and hardware view
- Filters USB/PCI/BIOS/EFI/TPM rows from hardware panel
- Disables unsupported "Add hardware" menu items
- Shows ⚡ bolt icon for microvm-tagged VMs
- Adds "⚡ Clone microvm" context menu on templates

## Test profiles

Development uses the low-power Atom x5-Z8350 2 GB boundary profile and a Core i7-12700 reference profile described in [Tested Hardware Profiles](cluster-hardware.md). The dated validation notes record scoped results rather than a managed-host inventory.
