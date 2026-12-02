## Fixes in v0.4.6

- **Guest agent:** `qemu-guest-agent` now locates its virtio port by identity,
  even when PCI device numbering changes and the udev symlink is missing.
  The host upgrade leaves existing guest disks unchanged. [Rebuild or repair
  existing guests and templates](docs/known-issues.md#repair-guest-agent-discovery-in-an-existing-guest).
- **Ephemeral runner:** `--image` requires a free template ID. To reuse an
  existing template, select it with `--template` and omit `--image`. New OCI
  templates record the requested reference and pulled manifest digest.
- **OCI builds:** `standard` and `full` template creation require
  `--trust-image` or the explicit trust checkbox in the web wizard. Preparation
  still runs image code as host root. Use only a trusted base image. The
  `minimal` profile skips package setup but still unpacks the image on the
  host. Runtime KVM isolation does not cover image preparation.

Tracks [#28](https://github.com/rcarmo/pve-microvm/issues/28). An isolated
builder for untrusted images remains open.
