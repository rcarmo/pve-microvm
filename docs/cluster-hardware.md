# Tested Hardware Profiles

pve-microvm has been tested on two hardware profiles. These are workload boundaries for development, not a fleet inventory.

| Profile | CPU | RAM | Purpose |
|---|---|---|---|
| Boundary | Intel Atom x5-Z8350 | 2 GB | Low-power, memory-constrained boot and lifecycle checks |
| Reference | Intel Core i7-12700 | Reference configuration | Performance and migration comparisons |

The exact Proxmox VE and QEMU versions for a test are recorded in the relevant validation note. Host and guest counts, storage capacity, topology and operational utilisation are not public compatibility requirements.

## Tested storage backends

Tests have covered these Proxmox VE storage types at different scopes:

- LVM-thin
- ZFS
- local directory storage
- SMB/CIFS
- Ceph/RBD

A passing test for one operation does not establish that every PVE storage operation or plugin combination has been live-tested. Recheck disk import, migration, backup, clone and snapshot behaviour for the storage selected in your deployment.
