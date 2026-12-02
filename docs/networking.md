# Networking & Storage Sharing

## Network model (v0.3.8+)

The Debian and Ubuntu `standard` and `full` templates configure systemd-networkd. They do not require a cloud-init drive for the generated network unit.

- **DHCP by default**: `20-microvm-dhcp.network` matches guest uplinks with
  `Name=eth* en*`, excluding Docker `veth` and bridge interfaces. The match has
  no MAC dependency and survives cloning. Other template families retain their own network setup.
- **Static IP**: write `/etc/microvm-static-net`:
  ```bash
  echo "ADDRESS=10.0.0.5/24 GATEWAY=10.0.0.1 DNS=1.1.1.1" > /etc/microvm-static-net
  reboot
  ```
- **No cloud-init drive** (scsi1) needed.
- **No MAC matching** — works with any interface name (`eth0`, `enp0s5`, etc.)

## Network interfaces

Uses `virtio-net-pci-non-transitional` with PCIe.

```bash
qm set 900 --net0 virtio,bridge=vmbr0              # Single NIC
qm set 900 --net0 virtio,bridge=vmbr0,tag=100       # VLAN
```

DHCP is configured via cloud-init and systemd-networkd (or dhclient fallback).

## Sharing host directories

### virtiofs (high performance, needs daemon)

```bash
# Host: start sharing before VM boot
pve-microvm-share 900 /path/to/workspace

# Start the VM, then inside guest:
mount -t virtiofs shared /mnt/shared

# Stop sharing:
pve-microvm-share 900 --stop
```

### 9p (simpler, no daemon)

```bash
# Host: configure before VM boot
pve-microvm-9p 900 /srv/data mytag

# Start VM, then inside guest:
mount -t 9p mytag /mnt/data -o trans=virtio,version=9p2000.L

# Management:
pve-microvm-9p 900 --list
pve-microvm-9p 900 --remove mytag
pve-microvm-9p 900 --clear
```

### Comparison

| | virtiofs | 9p |
|---|---|---|
| Daemon | virtiofsd required | None (QEMU built-in) |
| Performance | Better for large I/O | Good for most uses |
| Setup | More complex | Simpler |
| Hot-add | No (before boot) | No (before boot) |

## SSH agent forwarding (vsock)

Forward access to the host SSH agent over vsock:

```bash
# Host:
pve-microvm-ssh-agent <vmid> [--port 2222]

# Guest:
umask 077
mkdir -p /run/ssh-agent
export SSH_AUTH_SOCK=/run/ssh-agent/sock
socat UNIX-LISTEN:"$SSH_AUTH_SOCK",fork VSOCK-CONNECT:2:2222 &
ssh-add -l              # lists host keys
git clone git@github.com:org/repo.git
```

Stop forwarding explicitly on the host:

```bash
pve-microvm-ssh-agent <vmid> --stop
```

The guest-side port must match the host `--port`. The forwarder accepts vsock
connections only from the selected VM's CID (`VMID + 1000`). Private key bytes
stay on the host. Processes inside the target guest can request SSH signatures
from the host agent until forwarding stops or the VM exits.

## vsock communication

Each microvm gets a vsock CID (VMID + 1000). Host and guest communicate
without networking:

```bash
# Host → Guest:
socat - VSOCK-CONNECT:<cid>:<port>

# Guest → Host (CID 2 = host):
socat - VSOCK-CONNECT:2:<port>
```
