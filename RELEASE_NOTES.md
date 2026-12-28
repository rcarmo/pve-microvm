## Fixes in v0.4.10

- CI and release builds now lint the shell tools, web UI JavaScript, and
  Python, including Python embedded in the Proxmox patcher.
- The QemuServer patch regression test compiles the patched Perl fixture,
  checks that reapplying produces identical output, and checks that old
  duplicate hooks are repaired.

This patch adds validation and does not change guest runtime behaviour.
Running guests do not need a restart for this update.
