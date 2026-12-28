## Fixes in v0.4.9

- Fix literal HTML appearing at the top of **Create µVM** on Proxmox VE 9.3
  ([#33](https://github.com/rcarmo/pve-microvm/issues/33)).
- Show the generated command in a read-only text field that you can select and
  copy. **Copy Command** still copies the same command.

After upgrading, reload the Proxmox web UI to pick up the new script. This
patch changes the web UI only; running guests do not need a restart.
