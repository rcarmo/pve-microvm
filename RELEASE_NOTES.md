## v0.4.8: guest reboot, disk growth and Debian service updates

* The bundled Linux kernel now uses triple-fault reset on guest reboot
  ([#30](https://github.com/rcarmo/pve-microvm/issues/30)). Explicit `reboot=`
  choices and custom kernels are unchanged. Stop and start existing VMs to use
  the new default. The kernel remains 6.12.113.
* New standard and full Debian OCI templates install cloud-init and `e2fsprogs`
  before boot. A clone with a cloud-init drive can now grow its direct ext4 root
  on first boot ([#31](https://github.com/rcarmo/pve-microvm/issues/31)).
* Debian builds retain the base image's service policy during package installation,
  then remove the exact unowned Docker stub. Package-owned, diverted, symlinked
  and custom policies stay in place ([#32](https://github.com/rcarmo/pve-microvm/issues/32)).

Rebuild templates for the two guest fixes. Updating the host does not change
existing guest disks; see [recovery steps](docs/known-issues.md#repairing-debian-clones-built-before-048).

The Debian template's early static-network unit no longer waits for
`basic.target`. That ordering could make systemd drop the cloud-init stage
that runs `resizefs`, even when `resize2fs` was present.
