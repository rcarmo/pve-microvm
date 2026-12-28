# Changelog

## 0.4.10 (2026-12-28)

- Gate CI and releases on shell, JavaScript and Python lint, including code
  embedded in the patcher.
- Compile the generated QemuServer patch fixture and verify that reapplying
  the patch leaves the output byte-for-byte unchanged.

## 0.4.9 (2026-12-28)

- Fix literal HTML showing in the Create µVM dialog and its command preview on
  Proxmox versions that HTML-encode display-field values ([#33](https://github.com/rcarmo/pve-microvm/issues/33)).
- Show the generated command in a read-only text area. The copy button still
  copies the exact shell command.

## 0.4.8 (2026-12-26)

* Default to triple-fault reboot with the shipped kernel; honour explicit overrides.
* Install cloud-init and resize2fs before first boot for Debian OCI templates.
* Remove the stock unowned Docker service denial after Debian package setup.

## 0.4.7 (2026-12-05)

- Verify imported LVM qcow2 disks while active, after storage and VM ownership
  checks. Share the verifier between the template builder and common importer
  ([#29](https://github.com/rcarmo/pve-microvm/pull/29)).
- Release temporary activation on success and failure. Leave already-active
  volumes active; report both verification and deactivation errors.
- Extend tests for partial activation and cleanup failures. Linux remains
  6.12.113; host-root image preparation still requires a trusted base image.

## 0.4.6 (2026-12-02)

- Discover the guest-agent port by virtio identity and ship a launcher and unit
  for [repairing existing systemd guests](known-issues.md#repair-guest-agent-discovery-in-an-existing-guest).
- Reject `--image` when the selected template ID is already in use. Record the
  original OCI reference and local manifest digest in new template descriptions.
- Require explicit trust for standard/full host-root OCI preparation through the
  CLI, ephemeral runner and web wizard. Untrusted builds are not isolated.

## 0.4.5 (2026-12-02)

- Confine unpacked OCI rootfs writes within the guest root while following
  in-root merged-`/usr` and `/var/run` symlinks. Decode `findmnt` hex escapes
  as raw bytes, fail closed on mount-check errors, and block `mkfs.ext4` if
  mounts remain.
- Replace the open `socat` vsock SSH-agent listener with a VM-bound `AF_VSOCK`
  selector relay that checks peer CID, live QEMU `(pid, starttime)` and
  `SSH_AUTH_SOCK` identity. Lock `0700` runtime state, close inherited lock
  descriptors on daemon spawns, and locate `/usr/libexec/virtiofsd`.
- Validate and shell-quote Web UI wizard inputs, present a copyable command
  dialog with a `Sys.Console`-gated node shell button, pass `guestType: 'qemu'`
  to `PVE.window.Clone`, fix `Serial Console` invocation, and mark unsupported
  Options in the column renderer without mutating records.
- Register `virtio-mem` in `QemuServer.pm`, require 2 MiB alignment and at
  least 256 MiB base RAM, use `memory-backend-memfd` when `virtiofs` is active,
  use `virtio-balloon-device` for NetBSD MMIO guests, resolve PVE `cpu` models
  and flags, tokenise `args` once, serialise atomic live patching under
  `flock`, and watch `/usr/share/pve-manager/index.html.tpl` via `dpkg` trigger.
- Restore the missing OSv download, honour `--profile minimal` and explicit
  `--no-*` flags, protect `pve-oci-import` `scsi0` unless `--replace-root` is
  set, remove the Exo template's hardcoded root password, separate
  `pve-microvm-run` `stderr` from JSON `stdout` with timeout/signal support,
  unify `Makefile` and `debian/rules` installs, verify release kernel payloads
  and ORAS SHA-256 digests, and honour two-pass `rootwait`/`init=` in the
  shipped initrd. See [the 2026-12-02 audit](audit-2026-12-02.md).

## 0.4.4 (2026-12-01)

- Accept both current and legacy Proxmox VM disk types when verifying
  template imports. Fix the Debian guest setup here-document (#27).
- Require free cluster VM IDs for template, Exo and benchmark creation.
  `--refresh` no longer replaces an existing template (#26).
- Check the disposable VM's per-run identity under Proxmox's config lock
  before benchmark or ephemeral runner cleanup. Do not guess an ID when
  allocation fails.
- Retain Linux 6.12.113 and the AppArmor default.

## 0.4.3 (2026-11-23)

- Validate selected storage before template builds or refresh deletion.
- Show disk-import failures and verify registered backing volumes and attachment;
  remove guessed disk IDs. See [issue #25](https://github.com/rcarmo/pve-microvm/issues/25)
  and [cause and regression coverage](rca-issue-25.md).
- Add bug-report and feature-request forms. Bug reports require both versions.
- Retain Linux 6.12.113 and AppArmor-first LSM selection.

## 0.4.2 (2026-11-10)

- Fix live disk resize for microVMs with anonymous virtio devices. Resolve the
  disk through its legacy backend ID; preserve conventional VM node mapping.
  See [issue #24](https://github.com/rcarmo/pve-microvm/issues/24) and the
  [cause and validation](rca-issue-24.md).
- Add file-trigger and verified rollback handling for `Blockdev.pm`.
- Retain Linux 6.12.113 and the AppArmor-first LSM configuration.

## 0.4.1

* Enable AppArmor for Docker's `docker-default` profile. Select AppArmor before
  SELinux in the LSM list; Landlock and BPF stay active. SELinux remains built
  in and can be selected with a boot-time `lsm=` override.
* Check AppArmor build settings and boot-test actual enforcing-profile writes.
* Limit standard template network rules to guest uplinks, excluding Docker
  veth and bridge devices. Include udev to initialise network devices.

## 0.4.0

* Fix IPv4/IPv6 TUN policy routing and packet/connection marks (#23). Check the
  final kernel config and test real marked packets and firewall counters.
* Update the guest kernel from 6.12.22 to 6.12.113 in the same long-term series.
  Use `kernel/version` for the builder and CI source-cache key. See
  [configuration and tests](policy-routing.md).
* Create validated temporary/cache directories with one command. The measured
  helper workload uses 14.4% fewer instructions; path-isolation tests still pass.

## 0.3.29

* Fix full clones from running microVMs: unversioned `microvm` bypasses the PVE
  machine-version gate and uses the existing `qemu_drive_mirror` path. Other
  machine types retain their original version check and mirror selection (#22).
* Patch, preflight and trigger on `BlockJob.pm` alongside the existing PVE hooks.
  Track its original/checksums independently, preserve verified prior provenance,
  and refuse unsafe rollback when a live file or original has changed.
* Exercise fresh/legacy upgrades, repeated applies, file replacement, rollback,
  unsupported layouts and drive/blockdev dispatch in executable regressions.

## 0.3.28

* Enable EROFS and built-in LZ4, DEFLATE and ZSTD decompression for container
  images used by container image backing stores. Validate the generated configuration.
* Extend the isolated boot gate with plain and LZ4-compressed image mounts,
  data reads and read-only enforcement; retain Landlock ABI/confinement tests.

## 0.3.27

* Enable Landlock in the shipped 6.12.22 kernel and select it alongside existing
  LSMs. Check the effective normalised configuration and include that config in
  the package/release for inspection ([#21](https://github.com/rcarmo/pve-microvm/issues/21)).
* Add an unprivileged guest test for ABI 3+, allowed/denied writes, truncation,
  rename/refer protection and fork/exec inheritance.
* Reset host-only temporary/cache paths at the guest chroot boundary, fixing
  package-script `mktemp` failures introduced by project-owned host scratch.
* Analyse pre-release CPU/allocation profiles, then delete raw captures and
  disposable logs. Ordinary development tests no longer require profiling.

## 0.3.26

* Gracefully reload `pvedaemon` after package configuration and qemu-server
  triggers, preserving WebUI upgrade terminals while refreshing cached Perl
  code. Replaces the full restart introduced in 0.3.20 ([#20](https://github.com/rcarmo/pve-microvm/issues/20)).
* Execute both package-hook paths in regression tests; document the
  [root cause and recovery](rca-issue-20.md).

## 0.3.25

- Refuse template refresh for ordinary or running VMs; check prerequisites before deleting a template and abort on failed deletion.
- Preserve build directories whenever bind mounts remain or mount inventory fails, avoiding recursive deletion through host mounts.
- Download the 9Front image before decompressing it.
- Preserve non-zero guest exit codes in the ephemeral runner and clean up clones after configuration failures.

- Start the single packaged QEMU guest-agent service against `/dev/vport1p1` so minimal systemd guests do not depend on a missing named udev symlink.
- Remove legacy custom-agent units, stale drop-ins and service masks during template construction to prevent competing `qemu-ga` processes.
- Detect the packaged agent binary under `/usr/sbin` or `/usr/bin`, covering Debian/Ubuntu and Enterprise Linux templates.
- Add rootfs contract tests plus live Debian 13 and AlmaLinux 10.2 guest-agent validation.
- Detect managed disk formats through `PVE::Storage::parse_volname()` so file-backed qcow2 linked clones boot with the correct QEMU block driver.
- Fail command generation when PVE cannot identify a managed volume format instead of silently treating it as raw.
- Document storage-specific formats and the fixed `scsi0` root / `scsi1` cloud-init device order.
- Repair empty or dangling OCI `/etc/resolv.conf` files before chroot package installation.
- Fail template builds when apt, apk, dnf, microdnf, tdnf, or yum package installation fails instead of publishing a bare rootfs.
- Use NetworkManager with an autoconnect DHCP profile and full `util-linux` on Enterprise Linux 8/9/10; remove the unavailable `dhclient` fallback from that path.
- Add regression coverage for resolver repair, Enterprise Linux detection and package/service contracts.

## v0.3.9 (2026-05-15)

- Kernel overlay: add BPF_SYSCALL + BPF_JIT for Docker/runc support
- CI: bump GitHub Actions to v5/v3 (Node.js 22, no deprecation warnings)
- Workaround: Debian stock kernel for Docker workloads until kernel rebuild


## v0.3.5 (2026-04-27)

50 shipped features, 21 guest OS types.

### Features

- `qm create/start/stop/destroy` with microvm
- Serial console via `qm terminal` and PVE web UI (xterm.js)
- OCI image import and template cloning
- All PVE storage backends (LVM, LVM-thin, ZFS, Ceph, NFS)
- Pre-built microvm kernel (6.12.22 from defconfig)
- Web UI machine type dropdown + Create µVM dialog
- Balloon device for memory reporting
- Guest agent (virtio-serial, auto-retry)
- Networking (tap, bridge, VLAN, DHCP via cloud-init)
- `microvm-init` for minimal OCI images
- GitHub Actions CI/CD with kernel + initrd build
- Cloud-init / user-data — SSH keys, hostname, network config
- Linked clones — instant LVM snapshot cloning
- dpkg trigger — auto-reapply patches on `qemu-server` upgrades
- SSH agent forwarding via vsock (`pve-microvm-ssh-agent`)
- vsock host↔guest sockets (CID = VMID + 1000)
- virtiofs shared folders (`pve-microvm-share`)
- 9p filesystem sharing (`pve-microvm-9p`, no daemon needed)
- `qm shutdown` — graceful shutdown via guest agent
- Disk resize (`qm disk resize`)
- vzdump backup (stop-mode)
- Offline migration between nodes (shared storage, 2s on CIFS)
- HA support (ha-manager add/relocate, stop-migrate-start cycle)
- Snapshots (`qm snapshot`)
- Firewall integration (tap on vmbr0)
- Resource accounting (cluster resources)
- `onboot` / startup order
- Nested virtualization (KVM passthrough)
- Template profiles (minimal/standard/full, --no-docker, --no-ssh, --no-agent)
- Performance benchmarking (`pve-microvm-bench`)
- Ephemeral VMs (`pve-microvm-run`)

### Guest OS (21 types)

- 13 Linux: Debian, Ubuntu, Alpine, Fedora, Rocky, Alma, Amazon, Oracle, UBI, Photon, Azure Linux
- SmolBSD (NetBSD, 31ms boot, virtio-mmio)
- OpenWrt (router OS, 13 MB)
- OPNsense (FreeBSD firewall, 500 MB)
- 9Front (Plan 9)
- OSv (unikernel)
- gokrazy (Go appliance)
- Firecracker rootfs (ext4 import)

### Web UI

- Create µVM dialog with OCI image picker
- ⚡ amber bolt icon for microvm VMs
- xterm.js console (auto-selected for microvm)
- Panel hiding (BIOS/EFI/USB/PCI/TPM hidden)
- One-click clone from templates
- Context menu: serial console + clone
- Dark mode support

### Bug fixes (v0.3.1–v0.3.5)

- Cloud-init drive order: scsi0 always first (/dev/vda)
- `valid_drive_names()` returns 0 at runtime on qemu-server 9.1.6
- `drive_is_cdrom($drive, 1)` excluded cloud-init from detection
- dpkg trigger loop (interest-noawait)
- postinst refreshes deployed files idempotently on upgrade without restoring stale backups

### Audit safety follow-up (unreleased)

- Refuse rollback when backup provenance is unknown or patched PVE files have since changed. This intentionally blocks unsafe removal on legacy installs until an operator reconciles backups with the installed qemu-server version.
- Refuse unsupported QemuServer patch layouts rather than writing a false success marker.
- Recheck Machine.pm on the stamped apply fast path.
- Fail release kernel builds when required Kconfig options are missing.
- Preserve OCI import diagnostics and fail on disk attachment errors.
- Validate both upstream Perl layouts before applying either transform; verify backup contents as well as live files before rollback.
- Remove only the injected UI script during rollback, retaining unrelated upstream template changes.
- Reject missing, non-integer, or out-of-range guest-exec exit codes.
- Honor read-only drive configuration and CD-ROM write protection in QEMU arguments.
