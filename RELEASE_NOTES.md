# v0.4.4 — safe VM creation and template import fixes

- Fix template creation on newer Proxmox storage APIs. The template verifier
  accepts `vm-vol` and legacy `images` for VM disks, and still checks ownership,
  selected storage and backing size. The Debian guest setup script also keeps
  its nested unit-file quoting intact ([#27](https://github.com/rcarmo/pve-microvm/issues/27)).
- Require a free cluster VM ID for template, Exo and benchmark creation.
  **`--refresh` no longer replaces an existing template.** Build a replacement
  at a new ID and retire the old one separately in Proxmox. The web wizard
  checks the ID before launching the build shell ([#26](https://github.com/rcarmo/pve-microvm/pull/26)).
- Check the exact disposable guest under Proxmox's config lock before the
  benchmark or ephemeral runner stops or removes it. Failed creation or clone
  attempts do not run VM cleanup. The runner no longer guesses a VM ID when
  allocation fails.

If a failed build left an incomplete VM and an unused disk, inspect it with
`qm config <vmid>` and use a free ID to retry. See the [usage guide](docs/usage.md).

The guest kernel stays at Linux **6.12.113**, with AppArmor selected by default.
