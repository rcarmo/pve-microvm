# Known Issues

## Guest networking

Current Debian and Ubuntu templates install `udev` and use `systemd-networkd`.
The `20-microvm-dhcp.network` file matches guest uplinks named `eth*` or `en*`,
excluding Docker `veth` and bridge interfaces. Non-Enterprise-Linux RPM guests
use `microvm-dhcp.service` with `dhclient` as their network setup path.

## Repair guest-agent discovery in an existing guest

Templates created before the port-discovery fix may hardcode a numeric device
such as `/dev/vport1p1`. Adding `virtio-mem` or other PCI devices can change
that number. New systemd templates look for
`/dev/virtio-ports/org.qemu.guest_agent.0` and fall back to matching the port
name in `/sys/class/virtio-ports`. The service waits at most 60 seconds per
attempt and runs one `qemu-ga` process.

Upgrading the host package does not change guest disks. Rebuild an existing
template at a free VM ID and use the new ID for future clones, or apply this
repair to a full clone before converting it to a new template. Linked clones
and existing VMs need their own repair. Use the serial console if the agent
is down.

On the upgraded host, take `microvm-guest-agent` and
`microvm-guest-agent.service` from `/usr/share/pve-microvm/` and copy them into
the guest. In the guest, ensure the distro's `qemu-guest-agent` package is
installed, then run as root from the directory containing the copied files:

```sh
# If a legacy separate agent unit is present, disable it first:
# systemctl disable --now microvm-agent.service
systemctl unmask qemu-guest-agent.service
install -D -m 755 microvm-guest-agent /usr/local/sbin/microvm-guest-agent
install -D -m 644 microvm-guest-agent.service /etc/systemd/system/qemu-guest-agent.service
systemctl daemon-reload
systemctl enable qemu-guest-agent.service
systemctl restart qemu-guest-agent.service
```

Before restarting, review `systemctl cat qemu-guest-agent.service` and back
up and remove any old drop-ins that hardcode a device path or dependency.
Keep unrelated local overrides. Cold-boot a disposable clone and use
`qm agent <vmid> ping`, `qm guest exec <vmid> -- true` and `qm shutdown <vmid>`
to verify the repair before rolling it out.

## Serial console

Uses a custom `microvm-console.service` with `agetty --autologin root`
instead of the stock `serial-getty@ttyS0` which requires udev device
events that devtmpfs from initrd doesn't generate.

## Serial buffering

QEMU's serial chardev socket doesn't buffer when no client is connected.
Boot messages may be lost. Connect via `qm terminal` or the web UI Console.

## PCI: Fatal: No config space access function found

Harmless warning from the microvm boot. The guest kernel tries standard
PCI config space probing before the PCIe ECAM from microvm is initialized.
Does not affect device functionality — all virtio devices bind correctly.

## Cloud-init Perl warning (FIXED in qemu-server 9.1.8)

```
Use of uninitialized value in split at /usr/share/perl5/PVE/QemuServer/Cloudinit.pm line 115.
```

Harmless PVE warning when generating cloud-init ISO for microvms.
Cloud-init data is injected correctly despite the warning.

**Fixed**: This warning is resolved in `qemu-server` 9.1.8+.

## HA relocate (not live)

HA relocate works but performs stop→migrate→start (not live migration).
Expect 2-10 seconds of downtime during relocate depending on hardware.

## Cloud-init drive order (FIXED in v0.3.3)

On `qemu-server` < 9.1.8, the cloud-init ISO (`scsi1`) could appear as
`/dev/vda` before the root disk, breaking `root=/dev/vda` in the kernel
args.

**Root cause**: Three issues combined:
1. `PVE::QemuServer::Drive::valid_drive_names()` returns 0 items at
   runtime inside `config_to_command` on qemu-server 9.1.6
2. `is_microvm()` relied on `Machine::parse_machine()` which could fail
   on older qemu-server versions
3. Drive iteration order was not guaranteed

**Fix** (v0.3.3):
1. `is_microvm()` falls back to raw string match if parse fails
2. Drive loop iterates `keys %$conf` (not `valid_drive_names()`)
3. Sort guarantees scsi0 is always emitted first (`/dev/vda` = root)
4. Cloud-init ISO included as `/dev/vdb` (needed for config delivery)
5. Root filesystem labelled `microvm-root` for future LABEL= boot

Cloud-init does not move the root disk in current releases. Keep
`root=/dev/vda`; the data disk is `/dev/vdb`.

## File-backed linked clone detected as raw (FIXED in v0.3.23)

Releases through v0.3.22 called a nonexistent `PVE::Storage::volume_format()`
function. Because the call was inside `eval`, the failure was hidden and the
command builder defaulted to raw. A file-backed qcow2 linked clone was then
passed to QEMU as `format=raw` and failed to boot.

The command builder now reads the seventh value from
`PVE::Storage::parse_volname()`, which is PVE's actual volume format metadata.
Unknown formats and parser failures stop command generation instead of risking
writes through the wrong block driver. Explicit drive formats still take
priority, and RBD continues to use `format=rbd`.

## Imported qcow2 disks on LVM

Proxmox deactivates a logical volume once disk import completes. Import
verification temporarily activates the newly imported qcow2 volume so it can
read the image metadata before attaching the disk.

If an older build stopped with `imported backing volume is missing or empty`,
inspect the incomplete VM and its unused disks with `qm config <vmid>`. Retry
at a free VM ID after updating, and retire the incomplete VM separately once
you confirm it is safe to remove.

## Docker containers fail: bpf_prog_query not implemented (FIXED in v0.3.9)

Docker's runc requires BPF cgroup device controller support:

```
bpf_prog_query(BPF_CGROUP_DEVICE) failed: function not implemented
```

**Root cause**: The microvm kernel overlay had `CONFIG_CGROUP_BPF=y` but
not `CONFIG_BPF_SYSCALL=y`, so `CGROUP_BPF` was silently disabled by
`make olddefconfig`.

**Fix** (v0.3.9): Added `CONFIG_BPF_SYSCALL`, `CONFIG_BPF_JIT`,
`CONFIG_BPF_JIT_ALWAYS_ON` to the overlay. Requires kernel rebuild.

**Workaround**: Use the Debian stock kernel for Docker workloads:

```bash
# Inside the microvm, install the Debian kernel:
apt-get install -y linux-image-amd64

# On the host, extract and switch:
# Use a template-specific kernel path when required.
qm set <vmid> --args "-kernel /usr/share/pve-microvm/vmlinuz-docker ..."
```

### Repairing Debian clones built before 0.4.8

* **Guest panics on restart:** For the bundled kernel, the host now adds
  `reboot=t` to the QEMU kernel command line unless `reboot=` is already set.
  Stop and start the VM to pick up the new command line; a guest reboot alone
  keeps the old one. On an older host, add `reboot=t` inside the existing
  `-append` argument. Do not disable IBT.
* **Root disk grew but `/` did not:** In the guest, use `findmnt -no SOURCE,FSTYPE /`
  and `lsblk -f` to identify the filesystem. Only for an ext4 root directly on
  `/dev/vda`, install `e2fsprogs` and run `resize2fs /dev/vda`, then check
  `df -h /`. There is no partition to grow in this layout. A host upgrade does
  not install tools in existing guests.
* **Package installed but service did not restart:** Inspect `/usr/sbin/policy-rc.d`,
  its package ownership (`dpkg-query -S /usr/sbin/policy-rc.d`) and diversions
  (`dpkg-divert --list /usr/sbin/policy-rc.d`). Only move it aside if it is the
  unowned, undiverted debuerreotype Docker-build stub and not a local policy or
  symlink. Validate the affected service before restarting it. For OpenSSH, keep
  a console open, run `sshd -t`, restart `ssh.service`, then check a new SSH login.
