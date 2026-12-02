# Configuration Reference

## Supported options

| Option | Notes |
|---|---|
| `machine` | Must be `microvm` |
| `memory` | Total allocation (MiB); max when virtio-mem is active |
| `balloon` | Minimum memory (MiB) for auto-ballooning; PVE controller inflates/deflates between this and `memory` |
| `virtio-mem` | Hot-pluggable memory pool (MiB); subtracted from `memory` as dynamically-addable via virtio-mem |
| `cores` | vCPUs per socket |
| `sockets` | CPU sockets |
| `cpu` | QEMU/PVE CPU model. Both `host`/model shorthand and `cputype=<model>` are accepted. Supported modifiers are `flags=+feature;-feature`, `hidden=0|1`, `hv-vendor-id=<id>`, `phys-bits=<bits>` and `guest-phys-bits=<bits>`. PVE aliases `x86-64-v2`, `x86-64-v2-AES`, `x86-64-v3` and `x86-64-v4` expand to PVE's `qemu64` model and flag sets. `custom-<name>` requires PVE's CPUConfig resolver. Invalid models and flags are rejected. |
| `name` | Guest name |
| `args` | **Required** — must include `-kernel` and `-initrd` |
| `kvm` | Hardware virtualization (default: on) |
| `agent` | Guest agent (recommended) |
| `serial0` | Set to `socket` for `qm terminal` |
| `vga` | Set to `serial0` for PVE web console |
| `net0`–`net5` | virtio only; bridge, MAC, VLAN |
| `scsi0`–`scsi30` | Block devices (virtio-blk-pci on PCIe) |
| `affinity` | CPU pinning |
| `onboot` | Start on host boot |
| `tags` | Metadata (use `microvm` for ⚡ icon) |
| `protection` | Prevent accidental removal |
| `ciuser` | Cloud-init user |
| `cipassword` | Cloud-init password |
| `ipconfig0` | Cloud-init network (e.g. `ip=dhcp`) |
| `sshkeys` | Cloud-init SSH public keys |

## Unsupported options

| Option | Reason |
|---|---|
| `bios` | No BIOS/UEFI — direct kernel boot |
| `efidisk0` | No UEFI |
| `tablet` | No USB bus |
| `audio0` | No audio hardware |
| `usb0`–`usb14` | No USB bus |
| `hostpci0`–`hostpci15` | No PCI passthrough (PCIe is used internally) |
| `tpmstate0` | No TPM |
| `rng0` | Use virtio-rng instead |
| `parallel0`–`parallel2` | No ISA parallel port |

`vmgenid` and `smbios1` are auto-set by `qm create` but silently ignored.

These options are **automatically hidden** in the PVE web UI when
`machine: microvm` is selected.

## Example config

`/etc/pve/qemu-server/900.conf`:

```ini
agent: 1
args: -kernel /usr/share/pve-microvm/vmlinuz -initrd /usr/share/pve-microvm/initrd -append "console=ttyS0 root=/dev/vda rw quiet"
ciuser: root
cores: 2
ipconfig0: ip=dhcp
machine: microvm
memory: 512
name: my-sandbox
net0: virtio=BC:24:11:00:00:01,bridge=vmbr0
scsi0: local-lvm:vm-900-disk-0,size=2G
scsi1: local-lvm:vm-900-cloudinit,media=cdrom
serial0: socket
tags: microvm
vga: serial0
```

`scsi0` is always emitted first and is `/dev/vda`, matching the kernel's
`root=/dev/vda`. If present, the cloud-init disk at `scsi1` is `/dev/vdb` and
does not change the root argument. File-backed linked clones retain their qcow2
format through PVE storage metadata; block-backed LVM/ZFS volumes use raw.

## Automatic features

When `machine: microvm` is detected, `MicroVM.pm` automatically:

- Uses PCIe with `pcie=on` and non-transitional virtio devices
- Adds `virtio-balloon-pci-non-transitional` with `free-page-reporting=on` (guest returns freed pages to host automatically) and `deflate-on-oom=on` (reclaim balloon pages under OOM pressure)
- Supports active auto-ballooning via PVE `balloon` config — set `balloon: 512` with `memory: 2048` to allow the host to reclaim between 512 MB and 2048 MB
- Adds `virtio-mem-pci` for fine-grained live memory hot-add/remove when `virtio-mem` is set. The patch registers `virtio-mem` in `QemuServer.pm`, so configure it through PVE:
  ```bash
  qm set <vmid> --virtio-mem 1024
  ```
  The value is MiB, must be a multiple of 2 MiB, and must leave at least 256 MiB of base RAM. Grow or shrink live through QMP with `qom-set /objects/vmem0 requested-size <bytes>`.

Combining virtio-mem with virtiofs uses Linux `memfd` shared memory for the hotplug backend. That combination is available only for Linux PCIe guests and is unsupported for NetBSD MMIO guests. Combining active ballooning and virtio-mem can make both mechanisms compete for the same pages, so use one memory-control mechanism at a time.
- Adds `vhost-vsock-pci-non-transitional` with CID = VMID + 1000 (if `/dev/vhost-vsock` exists)
- Adds virtiofs device (if `pve-microvm-share` started a virtiofsd for this VM)
- Adds 9p share devices (if `pve-microvm-9p` configured shares for this VM)
- Injects `-initrd` automatically when using the shipped kernel
- Strips `vmgenid` and `smbios1` from config
- Sets `serial0: socket` if not already set
