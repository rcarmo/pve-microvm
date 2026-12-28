# Development

## Repository structure

```
pve-microvm/
├── Makefile
├── README.md
├── RELEASE_NOTES.md
├── LICENSE
├── debian/                           # Debian packaging
│   ├── changelog
│   ├── control
│   ├── rules
│   ├── pve-microvm.postinst          # Apply patches + dpkg trigger
│   ├── pve-microvm.prerm             # Revert patches
│   └── pve-microvm.triggers          # Watch qemu-server files
├── docs/                             # Documentation
│   ├── installation.md
│   ├── usage.md
│   ├── architecture.md
│   ├── configuration.md
│   ├── known-issues.md
│   ├── limitations.md
│   ├── troubleshooting.md
│   └── development.md
├── doc/                              # Config templates
│   ├── microvm-defaults.conf
│   └── microvm-images.conf
├── kernel/                           # Kernel build
│   ├── pve-microvm-6.12.config       # Overlay on defconfig
│   ├── build-kernel.sh               # Automated build
│   └── README.md
├── tools/                            # Runtime tools
│   ├── MicroVM.pm                    # Perl module
│   ├── microvm-init                  # Init for minimal images
│   ├── microvm-setup                 # First-boot package installer
│   ├── pve-microvm-patch             # Patch manager
│   ├── pve-microvm-template          # Template creator
│   ├── pve-oci-import                # OCI importer
│   ├── pve-microvm-share             # virtiofs share manager
│   ├── pve-microvm-9p               # 9p share manager (no daemon)
│   ├── pve-microvm-ssh-agent         # SSH agent forwarder
│   ├── pve-microvm-run               # Ephemeral VM runner
│   ├── pve-microvm-bench             # Boot time benchmarking
│   ├── pve-microvm-env.sh            # Project environment wrapper
│   ├── pve-microvm-early.service     # Early patch activation
│   └── lib/                          # Shared shell and safety helpers
├── scripts/                          # Development and profiling scripts
├── tests/                            # Local regression tests
├── ui/                               # Web UI extensions
│   ├── pve-microvm.css               # Icon + tag styles
│   └── pve-microvm.js                # Wizard, hardware view, clone menu
└── .github/workflows/
    ├── ci.yml                         # Test and package on push/PR
    ├── build.yml                      # Build kernel/package and release on tag
    └── prune-actions-artifacts.yml    # Remove expired workflow artifacts
```

## Building

```bash
# Build a development host package without a bundled kernel
make deb

# Build kernel, initrd and effective config
make kernel

# Require the three non-empty kernel artifacts in the package
REQUIRE_KERNEL=1 make deb

# Full release (done by CI on tag push)
git tag -a v0.X.Y -m "..." && git push origin v0.X.Y
```

A default `make deb` intentionally builds the host package without bundled kernel files. A bootable release build runs `make kernel`, then `REQUIRE_KERNEL=1 make deb`; release CI uses this fail-closed mode. The kernel build starts with x86_64 `defconfig`. It merges
`kernel/pve-microvm-6.12.config` and `kernel/pve-microvm-overlay.config`, then runs
`olddefconfig` to resolve dependencies. The retained `base-x86_64-6.1.config` is
a reference. `kernel/version` selects the default kernel, currently 6.12.113.
The build checks the final config before compilation and ships it as
`/usr/share/pve-microvm/kernel/build.config`.

Release CI boots the kernel with QEMU software CPU emulation (TCG). It checks
Landlock, EROFS, IPv4/IPv6 TUN policy routing and mark handling. See the
[policy-routing tests](policy-routing.md) for coverage and limits.

Run `git diff --check` and `make test` before submitting a patch. The test
suite starts with ShellCheck and shell, JavaScript and Python syntax checks,
including the Python embedded in `pve-microvm-patch`. For a quick lint pass,
run `bash scripts/lint.sh`. For workflow changes, also run `actionlint`.

The regression suite checks that the generated QemuServer patch compiles and
can be reapplied without changing the output. It does not need a live PVE
host. On a non-critical PVE node, still check the real Perl imports and
apply/reapply behaviour before rolling out changes to the patcher.

`make test-profile` collects CPU/allocation data, analyses it and deletes raw
profiles. It keeps concise results in `docs/profiling/`.

## Patch rollback

`pve-microvm-patch revert` checks current upstream files and stored backups against the SHA-256 manifests recorded during apply. It refuses rollback if either side changed or no trusted manifest exists. Do not overwrite newer Proxmox files to force a revert; recover the upstream state with:

```bash
apt-get install --reinstall qemu-server pve-manager
```

## Testing locally

```bash
scp tools/MicroVM.pm root@pve:/usr/share/perl5/PVE/QemuServer/MicroVM.pm
scp ui/pve-microvm.js root@pve:/usr/share/pve-manager/js/pve-microvm.js
ssh root@pve qm create 999 --machine microvm --memory 128
ssh root@pve qm destroy 999
```

## Key source references

- `tools/MicroVM.pm` — QEMU command generation, device selection, config validation
- `tools/pve-microvm-patch` — Python-based patching of `Machine.pm`, `QemuServer.pm`, `BlockJob.pm` and `Blockdev.pm`
- `ui/pve-microvm.js` — ExtJS monkey-patches for PVE web UI
- `kernel/build-kernel.sh` — defconfig + overlay + module + initrd build
- `kernel/pve-microvm-6.12.config` — kernel config overlay

## References

- [QEMU microvm docs](https://www.qemu.org/docs/master/system/i386/microvm.html)
- [Proxmox `qemu-server` source](https://git.proxmox.com/git/qemu-server.git)
- [Proxmox `pve-manager` source](https://git.proxmox.com/git/pve-manager.git)
- [virtio-mmio specification](https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html)
