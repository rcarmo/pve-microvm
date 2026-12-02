# High Availability and Migration

## Offline migration

A microVM can migrate offline between Proxmox VE nodes that expose the VM's storage:

```bash
qm shutdown <vmid>
qm migrate <vmid> <target-node>
qm start <vmid>
```

QEMU's `microvm` machine type does not support online migration.

## HA relocation

```bash
ha-manager add vm:<vmid> --group <ha-group> --state started
ha-manager relocate vm:<vmid> <target-node>
ha-manager remove vm:<vmid>
```

HA relocation performs a stop, migrate and start sequence. Downtime depends on storage, guest shutdown and host scheduling.

## Requirements

- Every node in the migration path must see the VM disk through compatible shared storage.
- Test the target node's PVE version, QEMU command generation and kernel package before rollout.
- Stage migration on representative PVE hosts. The tested storage types are LVM-thin, ZFS, local directory, SMB/CIFS and Ceph/RBD at their documented operation scopes.
