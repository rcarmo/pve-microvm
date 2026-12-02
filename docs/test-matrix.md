# Test Matrix

Last updated: 2026-04-24

Results were collected on isolated Proxmox VE test hosts using the boundary Atom x5-Z8350 2 GB and Core i7-12700 reference profiles. See [Tested Hardware Profiles](cluster-hardware.md).

## Linux distributions

| Image | Size | Pkg mgr | Template | Boundary profile | Reference profile |
|---|---|---|---|---|---|
| `alpine:3.21` | 3 MB | apk | ✅ | ✅ | ✅ |
| `redhat/ubi9-micro` | 6 MB | microdnf | ✅ | ✅ | ✅ |
| `photon:5.0` | 15 MB | tdnf | ✅ | ✅ | ✅ |
| `debian:trixie-slim` | 28 MB | apt | ✅ | ✅ | ✅ |
| `ubuntu:24.04` | 28 MB | apt | ✅ | ✅ | ✅ |
| `azurelinux/base/core:3.0` | 30 MB | tdnf | ✅ | ✅ | ✅ |
| `almalinux:9-minimal` | 34 MB | dnf | ✅ | ✅ | ✅ |
| `redhat/ubi9-minimal` | 38 MB | microdnf | ✅ | ✅ | ✅ |
| `rockylinux:9-minimal` | 44 MB | dnf | ✅ | ✅ | ✅ |
| `oraclelinux:9-slim` | 45 MB | dnf | ✅ | ✅ | ✅ |
| `amazonlinux:2023` | 52 MB | dnf | ✅ | ✅ | ✅ |
| `fedora:41` | 57 MB | dnf | ✅ | ✅ | ✅ |

## Non-Linux / specialist OS

| Image | Type | Size | Template | Boundary profile | Reference profile |
|---|---|---|---|---|---|
| `9front` | Plan 9 | 239 MB | ✅ | ✅ | — |
| `osv` | Unikernel | 2.5 MB | ✅ | ✅ | — |
| `gokrazy` | Go appliance | varies | instructions | — | — |
| Firecracker rootfs | ext4 | varies | `qm importdisk` | ✅ (compat) | — |
| `openwrt` | Router OS | 13 MB | ✅ | ✅ | — |
| `opnsense` | Firewall (FreeBSD) | 500 MB | ✅ | — | ✅ |
| `smolbsd` | NetBSD microvm | 20 MB | ✅ | — | ✅ |

## Features

| Feature | Boundary profile | Reference profile |
|---|---|---|
| `qm create/start/stop/destroy` | ✅ | ✅ |
| Serial console (`qm terminal`) | ✅ | ✅ |
| PVE web UI (xterm.js) | ✅ | ✅ |
| Cloud-init (hostname, DHCP, SSH keys) | ✅ | ✅ |
| Guest agent | ✅ | ✅ |
| Graceful shutdown | ✅ | ✅ |
| Networking (DHCP) | ✅ | ✅ |
| Linked clones | ✅ | ✅ |
| Disk resize | ✅ | — |
| Snapshots | ✅ | — |
| vzdump backup | ✅ | — |
| vsock (`/dev/vsock`) | ✅ | — |
| virtiofs | ✅ | — |
| 9p filesystem sharing | ✅ (QEMU args) | — |
| SSH agent forwarding | ✅ | — |
| Template profiles | ✅ | ✅ |
| Offline migration | ✅ Boundary profile→Reference profile | ✅ Reference profile→Boundary profile |
| HA (ha-manager) | ✅ | ✅ |
| HA relocate | ✅ | ✅ |
| GUI (panel hiding, clone, icon) | ✅ | ✅ |

## Hardware and storage scope

The boundary and reference columns use the profiles in [Tested Hardware Profiles](cluster-hardware.md). Selected operations have been tested with LVM-thin, ZFS, local directory, SMB/CIFS and Ceph/RBD storage. A tick applies only to the operation and versions recorded in the corresponding validation note.

## Legend

- ✅ — tested and confirmed working
- — — not yet tested
