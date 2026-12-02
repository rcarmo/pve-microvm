# v0.3.27 validation and rollout

On 2026-10-07, v0.3.27 was published and deployed in stages to isolated Proxmox VE test hosts. Existing guest and daemon identities remained unchanged during the package upgrade. Guest-agent checks and package-state audits passed.

## Landlock checks

* The normalised kernel config has `CONFIG_SECURITY=y`, `CONFIG_SECURITYFS=y`,
  `CONFIG_SECURITY_LANDLOCK=y` and an LSM list preserving the existing defaults.
* Local and release-CI isolated QEMU/TCG boots passed the active-LSM and
  unprivileged ABI/enforcement gate. No disks or networking are attached to that
  test.
* A disposable normal Debian guest on an isolated test host booted both the local kernel and the
  exact published kernel/initrd. Active LSMs were
  `capability,landlock,selinux,bpf`; Landlock reported **ABI 6**, UID **65534**.
* Allowed-directory write/truncate/rename passed. Outside write/create/truncate
  and rename were denied. Restrictions survived fork and exec. The guest agent
  reported zero restarts. The disposable templates and clones were purged.
