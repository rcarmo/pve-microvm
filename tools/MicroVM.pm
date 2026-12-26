package PVE::QemuServer::MicroVM;

use strict;
use warnings;

use PVE::QemuServer::Helpers;
use PVE::QemuServer::Machine;
use PVE::QemuServer::Drive;
use PVE::QemuServer::Network;
use PVE::QemuServer::Agent;
use PVE::Storage;
use PVE::Tools qw(run_command);
use Text::ParseWords ();

use base 'Exporter';
our @EXPORT_OK = qw(is_microvm microvm_config_to_command microvm_validate_config);

=head1 NAME

PVE::QemuServer::MicroVM - QEMU microvm machine type support for Proxmox VE

=head1 DESCRIPTION

Provides command-line generation and config validation for QEMU's microvm
machine type. Linux guests use virtio-*-pci-non-transitional devices on the
machine's PCIe bus, while NetBSD guests use virtio-mmio-compatible devices.
Guests have no display, USB, or UEFI, and boot via direct kernel loading.

=cut

our $RUNTIME_DIR = '/var/run/pve-microvm';
our $SHIPPED_INITRD = '/usr/share/pve-microvm/initrd';

# Features that are NOT supported on microvm — error if explicitly set.
my @UNSUPPORTED_OPTIONS = qw(bios tablet spice_enhancements ivshmem);
my $UNSUPPORTED_DEVICE_RE = qr/^(?:hostpci|usb|parallel|audio|efidisk|tpmstate|rng)\d*$/;

# Options silently ignored on microvm (auto-set by qm create, harmless)
my @IGNORED_OPTIONS = qw(
    vmgenid smbios1
);

# VGA values allowed on microvm (serial console redirect, or none)
my %ALLOWED_VGA = map { $_ => 1 } qw(serial0 serial1 serial2 serial3 none);

=head2 is_microvm($conf)

Returns true if the VM configuration uses the microvm machine type.

=cut

sub is_microvm {
    my ($conf) = @_;
    # Primary: use Machine.pm parser
    my $machine_conf = eval { PVE::QemuServer::Machine::parse_machine($conf->{machine}) };
    if ($machine_conf && $machine_conf->{type}) {
        return $machine_conf->{type} =~ m/^microvm/ ? 1 : 0;
    }
    # Fallback: raw string match (survives parse_machine failures on older qemu-server)
    return ($conf->{machine} || '') =~ m/^microvm/ ? 1 : 0;
}

=head2 microvm_validate_config($conf)

Dies if the configuration contains options incompatible with microvm.

=cut

sub _parse_qemu_args {
    my ($args_str) = @_;

    die "unable to parse args: empty args string\n"
        if !defined($args_str) || $args_str eq '';
    my @args = eval { Text::ParseWords::parse_line('\\s+', 0, $args_str) };
    die "unable to parse args: unterminated quote\n" if $@ || !@args;
    die "unable to parse args: empty argument token\n"
        if grep { !defined($_) || $_ eq '' } @args;
    return @args;
}

sub microvm_validate_config {
    my ($conf) = @_;

    return [] if !is_microvm($conf);

    for my $opt (keys %$conf) {
        next if !defined($conf->{$opt});
        die "option '$opt' is not supported with microvm machine type\n"
            if (grep { $_ eq $opt } @UNSUPPORTED_OPTIONS)
                || $opt =~ $UNSUPPORTED_DEVICE_RE;
    }

    # VGA: only serial redirect or none is allowed (no actual VGA hardware)
    if (defined($conf->{vga})) {
        my $vga_type = $conf->{vga};
        $vga_type =~ s/,.*//;  # strip options like memory=X
        if (!$ALLOWED_VGA{$vga_type}) {
            die "vga '$vga_type' is not supported with microvm — use 'serial0' or 'none'\n";
        }
    }

    # vmgenid and smbios1 are intentionally ignored. serial0 is emitted
    # unconditionally by the command builder, so validation must not mutate
    # the caller's configuration to represent those facts.

    if (defined($conf->{'virtio-mem'})) {
        my $virtio_mem = $conf->{'virtio-mem'};
        die "virtio-mem must be a non-negative integer\n"
            if $virtio_mem !~ /\A\d+\z/;
        if ($virtio_mem > 0) {
            die "virtio-mem must be aligned to 2 MiB blocks\n"
                if $virtio_mem % 2 != 0;
            my $base_memory = ($conf->{memory} || 512) - $virtio_mem;
            die "virtio-mem leaves less than 256 MiB of base memory\n"
                if $base_memory < 256;
        }
    }

    my @args = _parse_qemu_args($conf->{args});
    my $kernel_index;
    for (my $i = 0; $i + 1 < @args; $i++) {
        next unless $args[$i] eq '-kernel' && $args[$i + 1] !~ /^-/;
        $kernel_index = $i;
        last;
    }
    die "microvm requires a kernel — set 'args: -kernel /path/to/vmlinuz' in VM config\n"
        if !defined($kernel_index);
    my $kernel_arg = $args[$kernel_index + 1];
    my $is_netbsd = $kernel_arg =~ m/netbsd/i ? 1 : 0;

    if ($is_netbsd && ($conf->{'virtio-mem'} || 0) > 0) {
        die "virtio-mem requires PCIe and is not supported with NetBSD virtio-mmio guests\n";
    }

    if ($kernel_arg eq '/usr/share/pve-microvm/vmlinuz') {
        my $add_initrd = !(grep { $_ eq '-initrd' } @args) && -f $SHIPPED_INITRD;
        splice(@args, $kernel_index + 2, 0, '-initrd', $SHIPPED_INITRD) if $add_initrd;
        my $has_append = 0;
        for (my $i = 0; $i + 1 < @args; $i++) {
            next if $args[$i] ne '-append';
            $has_append = 1;
            my $cmdline = \$args[++$i];
            if ($add_initrd && $$cmdline !~ /(?:\A|\s)rdinit=/) {
                $$cmdline =~ s/console=ttyS0/rdinit=\/init console=ttyS0/;
            }
            # Keep the reset option on the kernel side of any init arguments.
            my $explicit = $$cmdline =~ /(?:^|\s)reboot=/;
            if ($explicit && $$cmdline =~ /(?:^|\s)--(?:\s|$)/) {
                $explicit = substr($$cmdline, 0, $-[0]) =~ /(?:^|\s)reboot=/;
            }
            $$cmdline = "reboot=t $$cmdline" unless $explicit;
        }
        push @args, '-append', 'reboot=t' unless $has_append;
    }

    return (\@args, $is_netbsd);
}

=head2 microvm_config_to_command($storecfg, $vmid, $conf, $defaults, $options)

Generate the QEMU command line for a microvm guest. This is a stripped-down
version of the main config_to_command that skips PCI, VGA, ACPI, USB, BIOS,
and other features not supported by the microvm machine type.

Returns ($cmd, $vollist) where $cmd is an arrayref of command-line arguments
and $vollist is an arrayref of storage volume IDs used.

=cut

sub _managed_volume_format {
    my ($storecfg, $volid, $explicit_format, $is_rbd) = @_;

    return $explicit_format if $explicit_format;

    my (undef, undef, undef, undef, undef, undef, $detected_format) =
        PVE::Storage::parse_volname($storecfg, $volid);
    die "unable to detect disk format for '$volid'\n"
        if !$detected_format;

    return $is_rbd ? 'rbd' : $detected_format;
}

sub microvm_config_to_command {
    my ($storecfg, $vmid, $conf, $defaults, $options) = @_;

    my ($forcemachine, $forcecpu) =
        $options->@{qw(force-machine force-cpu)};

    my ($kernel_args, $is_netbsd) = microvm_validate_config($conf);

    my $cmd = [];
    my $vollist = [];

    my $arch = PVE::QemuServer::Helpers::get_vm_arch($conf);
    my $kvm_binary = PVE::QemuServer::Helpers::get_command_for_arch($arch);
    my $kvm = $conf->{kvm} // 1;

    # CPU affinity
    if ($conf->{affinity}) {
        push @$cmd, '/usr/bin/taskset', '--cpu-list', '--all-tasks', $conf->{affinity};
    }

    push @$cmd, $kvm_binary;
    push @$cmd, '-id', $vmid;

    my $vmname = $conf->{name} || "vm$vmid";
    $vmname =~ s/,/,,/g;
    push @$cmd, '-name', "guest=$vmname,debug-threads=on";

    # microvm machine type with minimal features enabled.

    # isa-serial=on  — needed for serial console
    # rtc=on         — needed for timekeeping
    # pit/pic=off    — not needed, reduces attack surface
    if ($is_netbsd) {
        # SmolBSD/NetBSD: virtio-mmio, no ACPI, no PCIe
        push @$cmd, '-M', 'microvm,x-option-roms=off,pit=off,pic=off,isa-serial=on,rtc=on,acpi=off';
    } else {
        # Linux: PCIe mode for reliable virtio device discovery
        push @$cmd, '-M', 'microvm,x-option-roms=off,pit=off,pic=off,isa-serial=on,rtc=on,acpi=on,pcie=on';
    }

    # Use qboot for instant kernel loading (Linux only — NetBSD uses PVH direct boot)
    if (!$is_netbsd) {
        my $qboot = '/usr/share/kvm/qboot.rom';
        if (-f $qboot) {
            push @$cmd, '-bios', $qboot;
        }
    }

    push @$cmd, '-no-shutdown';
    push @$cmd, '-nodefaults';
    push @$cmd, '-no-user-config';
    push @$cmd, '-nographic';

    # KVM acceleration
    if ($kvm) {
        if (!defined PVE::QemuServer::kvm_version()) {
            die "KVM virtualisation configured, but not available.\n";
        }
        push @$cmd, '-enable-kvm';
    }

    # QMP socket — required for qm monitor/status/stop
    my $qmpsocket = PVE::QemuServer::Helpers::qmp_socket(
        { name => "VM $vmid", id => $vmid, type => 'qmp' }
    );
    push @$cmd, '-chardev', "socket,id=qmp,path=$qmpsocket,server=on,wait=off";
    push @$cmd, '-mon', "chardev=qmp,mode=control";

    # qmeventd event socket — without it guest-initiated shutdowns are never
    # reaped: QEMU (running with -no-shutdown) stays in 'paused (shutdown)'
    # and qm shutdown / qm reboot hang until timeout
    my $kvmver = PVE::QemuServer::Helpers::kvm_user_version();
    my $reconnect_param = PVE::QemuServer::Helpers::min_version($kvmver, 9, 2)
        ? "reconnect-ms=5000" : "reconnect=5";
    push @$cmd, '-chardev', "socket,id=qmp-event,path=/var/run/qmeventd.sock,$reconnect_param";
    push @$cmd, '-mon', "chardev=qmp-event,mode=control";

    # PID file — required for PVE process tracking
    push @$cmd, '-pidfile', PVE::QemuServer::Helpers::vm_pidfile_name($vmid);
    push @$cmd, '-daemonize';

    # ── CPU ──────────────────────────────────────────────────────
    my $sockets = $conf->{sockets} || 1;
    my $cores = $conf->{cores} || 1;
    my $maxcpus = $sockets * $cores;
    my $vcpus = $conf->{vcpus} || $maxcpus;
    push @$cmd, '-smp', "$vcpus,sockets=$sockets,cores=$cores,maxcpus=$maxcpus";

    if ($forcecpu) {
        push @$cmd, '-cpu', $forcecpu;
    } elsif (defined($conf->{cpu}) && length($conf->{cpu})) {
        my @parts = split(/,/, $conf->{cpu}, -1);
        my $model;
        my @flags;
        my ($hidden_overridden, $vendor_overridden) = (0, 0);
        for my $part (@parts) {
            if ($part =~ /\Acputype=(.*)\z/) {
                die "invalid cpu option 'duplicate cputype'\n" if defined($model);
                $model = $1;
            } elsif ($part =~ /\Aflags=(.*)\z/) {
                for my $flag (split(/;/, $1, -1)) {
                    die "invalid cpu flag '$flag'\n"
                        if $flag !~ /\A[+-][A-Za-z0-9_.-]+\z/;
                    push @flags, $flag;
                }
            } elsif ($part =~ /\Ahidden=1\z/) {
                $hidden_overridden = 1;
                push @flags, 'kvm=off';
            } elsif ($part =~ /\Ahidden=0\z/) {
                $hidden_overridden = 1;
                # The CPU default exposes KVM state; no QEMU override is needed.
            } elsif ($part =~ /\Ahv-vendor-id=([A-Za-z0-9_-]{1,12})\z/) {
                $vendor_overridden = 1;
                push @flags, "hv-vendor-id=$1";
            } elsif ($part eq 'phys-bits=host') {
                push @flags, 'host-phys-bits=on';
            } elsif ($part =~ /\Aphys-bits=(\d+)\z/ && $1 >= 8 && $1 <= 64) {
                push @flags, "phys-bits=$1";
            } elsif ($part =~ /\Aguest-phys-bits=(\d+)\z/ && $1 >= 32 && $1 <= 64) {
                push @flags, "guest-phys-bits=$1";
            } elsif ($part =~ /\A[A-Za-z0-9_.-]+\z/ && !defined($model)) {
                $model = $part;
            } else {
                die "invalid cpu option '$part'\n";
            }
        }
        if (!defined($model)) {
            $model = $kvm ? 'host' : 'kvm64';
            unshift @flags, '+invtsc' if $kvm && $is_netbsd;
        }
        my %alias = (
            'x86-64-v2' => ['qemu64', qw(+popcnt +pni +sse4.1 +sse4.2 +ssse3)],
            'x86-64-v2-AES' => ['qemu64', qw(+aes +popcnt +pni +sse4.1 +sse4.2 +ssse3)],
            'x86-64-v3' => ['qemu64', qw(+aes +popcnt +pni +sse4.1 +sse4.2 +ssse3
                +avx +avx2 +bmi1 +bmi2 +f16c +fma +abm +movbe +xsave)],
            'x86-64-v4' => ['qemu64', qw(+aes +popcnt +pni +sse4.1 +sse4.2 +ssse3
                +avx +avx2 +bmi1 +bmi2 +f16c +fma +abm +movbe +xsave
                +avx512f +avx512bw +avx512cd +avx512dq +avx512vl)],
            'Icelake-Client' => ['Icelake-Server'],
            'Icelake-Client-noTSX' => ['Icelake-Server-noTSX'],
        );
        if (exists($alias{$model})) {
            my ($reported_model, @model_flags) = @{$alias{$model}};
            $model = $reported_model;
            unshift @flags, @model_flags;
        }
        if ($model =~ /\Acustom-(.+)\z/) {
            my $cpu_config = 'PVE::QemuServer::CPUConfig';
            if ($cpu_config->can('get_custom_model')) {
                my $resolve = $cpu_config->can('get_custom_model');
                my $resolved = eval { $resolve->($model) };
                die "unable to resolve custom CPU '$model': $@" if $@;
                if (ref($resolved) eq 'HASH') {
                    my @resolved_flags = split(/;/, $resolved->{flags} // '', -1);
                    for my $flag (@resolved_flags) {
                        next if $flag eq '';
                        die "invalid custom CPU flag '$flag'\n"
                            if $flag !~ /\A[+-][A-Za-z0-9_.-]+\z/;
                    }
                    @resolved_flags = grep { length($_) } @resolved_flags;
                    push @resolved_flags, 'kvm=off'
                        if $resolved->{hidden} && !$hidden_overridden;
                    push @resolved_flags, "hv-vendor-id=$resolved->{'hv-vendor-id'}"
                        if defined($resolved->{'hv-vendor-id'}) && !$vendor_overridden;
                    unshift @flags, @resolved_flags;
                    $model = $resolved->{'reported-model'} // 'kvm64';
                } elsif (defined($resolved) && !ref($resolved)) {
                    $model = $resolved;
                } else {
                    die "unable to resolve custom CPU model '$model'\n";
                }
            } else {
                die "custom CPU model '$model' is not available: PVE CPUConfig resolver is not loaded\n";
            }
        }
        die "invalid cpu model '$model'\n"
            if !defined($model) || $model !~ /\A[A-Za-z0-9_.-]+\z/;
        push @$cmd, '-cpu', $model . join('', map { ",$_" } @flags);
    } elsif ($kvm && $is_netbsd) {
        push @$cmd, '-cpu', 'host,+invtsc';  # invariant TSC: 10x faster boot
    } elsif ($kvm) {
        push @$cmd, '-cpu', 'host';
    }

    # ── Memory ───────────────────────────────────────────────────
    my $memory = $conf->{memory} || 512;
    die "runtime directory $RUNTIME_DIR must not be a symbolic link\n"
        if -l $RUNTIME_DIR;
    my $virtiofs_socket = "$RUNTIME_DIR/${vmid}-virtiofs.sock";
    my $has_virtiofs = !-l $virtiofs_socket && -S $virtiofs_socket ? 1 : 0;
    if ($is_netbsd && $has_virtiofs) {
        die "9p/virtiofs require PCIe and are unsupported in NetBSD mode\n";
    }
    # PVE balloon target ($conf->{balloon}) is applied post-start via QMP by
    # pvestatd's balloon controller; no command-line action is needed here.
    my $virtio_mem_size = $conf->{'virtio-mem'};  # optional: virtio-mem hotplug pool in MB
    my $base_memory = defined($virtio_mem_size) && $virtio_mem_size > 0
        ? $memory - $virtio_mem_size : $memory;

    if (defined($virtio_mem_size) && $virtio_mem_size > 0) {
        # virtio-mem: base memory is fixed, extra pool is hot-pluggable.
        # Total guest-visible max = $memory.
        my $maxmem = $memory;
        push @$cmd, '-m', "${base_memory}M,slots=1,maxmem=${maxmem}M";
        # Memory backend for the virtio-mem region. A memfd-backed virtiofs
        # configuration requires shared backing for the hotplug pool too.
        if ($has_virtiofs) {
            push @$cmd, '-object', "memory-backend-memfd,id=vmem0,size=${virtio_mem_size}M,share=on";
        } else {
            push @$cmd, '-object', "memory-backend-ram,id=vmem0,size=${virtio_mem_size}M";
        }
        push @$cmd, '-device', "virtio-mem-pci,id=vmem0,memdev=vmem0,node=0,requested-size=0";
    } else {
        push @$cmd, '-m', "${memory}M";
    }

    # ── Balloon device ───────────────────────────────────────────
    # virtio-balloon with free-page-reporting (guest returns freed pages to
    # host via MADV_FREE automatically) and deflate-on-oom (guest reclaims
    # ballooned pages under memory pressure instead of OOM-killing).
    my @balloon_flags = (
        $is_netbsd ? 'virtio-balloon-device' : 'virtio-balloon-pci-non-transitional',
        'id=balloon0',
        'free-page-reporting=on',
        'deflate-on-oom=on',
    );
    push @$cmd, '-device', join(',', @balloon_flags);

    # If PVE balloon target is set, the QMP controller can inflate/deflate
    # between $balloon_target and $memory.  The target is applied post-start
    # by PVE's balloon_stat monitoring via QMP balloon commands.  We just
    # need the device present with the correct max (already set via -m).

    # ── Serial console ───────────────────────────────────────────
    # Primary console for microvm — accessible via `qm terminal $vmid`
    my $serial_socket = "/var/run/qemu-server/${vmid}.serial0";
    push @$cmd, '-chardev', "socket,id=serial0,path=$serial_socket,server=on,wait=off";
    push @$cmd, '-serial', 'chardev:serial0';

    # ── Guest agent (optional) ───────────────────────────────────
    my $guest_agent = eval { PVE::QemuServer::Agent::parse_guest_agent($conf->{agent}) } // {};
    if ($guest_agent->{enabled} && !$is_netbsd) {
        my $qgasocket = PVE::QemuServer::Helpers::qmp_socket(
            { name => "VM $vmid", id => $vmid, type => 'qga' }
        );
        push @$cmd, '-chardev', "socket,path=$qgasocket,server=on,wait=off,id=qga0";
        push @$cmd, '-device', 'virtio-serial-pci-non-transitional';
        push @$cmd, '-device', 'virtserialport,chardev=qga0,name=org.qemu.guest_agent.0';
    }

    # ── Block devices ────────────────────────────────────────────
    # Use virtio-blk-pci-non-transitional (virtio-mmio.
    # Supports all PVE storage backends: local dir, LVM, LVM-thin, ZFS,
    # Ceph/RBD, NFS, CIFS, GlusterFS — anything PVE::Storage::path() resolves.
    #
    # Storage type → what QEMU sees:
    #   local dir   → /var/lib/vz/images/<vmid>/vm-<vmid>-disk-0.qcow2
    #   LVM         → /dev/<vg>/vm-<vmid>-disk-0              (raw block)
    #   LVM-thin    → /dev/<vg>/vm-<vmid>-disk-0              (raw block)
    #   ZFS         → /dev/zvol/<pool>/vm-<vmid>-disk-0       (raw block)
    #   Ceph/RBD    → rbd:<pool>/vm-<vmid>-disk-0             (librbd)
    #   NFS/CIFS    → /mnt/pve/<store>/images/<vmid>/...      (file)
    my %bus_rank = (scsi => 0, virtio => 1, sata => 2, ide => 3);
    my @drive_keys = sort {
        my $root_rank = ($a eq 'scsi0' && $b ne 'scsi0') ? -1
            : ($b eq 'scsi0' && $a ne 'scsi0') ? 1 : 0;
        if ($root_rank) {
            $root_rank;
        } else {
            my ($a_bus, $a_index) = $a =~ /\A([a-z]+)(\d+)\z/;
            my ($b_bus, $b_index) = $b =~ /\A([a-z]+)(\d+)\z/;
            ($bus_rank{$a_bus} <=> $bus_rank{$b_bus}) || ($a_index <=> $b_index);
        }
    } grep { /^(scsi|virtio|ide|sata)\d+$/ } keys %$conf;
    for my $ds (@drive_keys) {
        next if !$conf->{$ds};
        next if $ds =~ m/^(efidisk|tpmstate)/;

        my $drive = PVE::QemuServer::Drive::parse_drive($ds, $conf->{$ds});
        next if !$drive;

        my $volid = $drive->{file};
        next if !$volid;
        # Cloud-init and other cdroms are included as virtio-blk
        # (cloud-init reads its config from this device)
        # Drive order is guaranteed by the sort above: scsi0 first = /dev/vda

        my ($path, $format);
        my $is_rbd = 0;
        my $scfg;

        if ($volid =~ m|^/|) {
            # Absolute path (raw file or block device)
            $path = $volid;
            $format = $drive->{format} || 'raw';
        } else {
            # PVE-managed volume — resolve through storage layer
            my ($storeid) = PVE::Storage::parse_volume_id($volid, 1);
            $scfg = $storeid ? PVE::Storage::storage_config($storecfg, $storeid) : undef;

            ($path, undef) = PVE::Storage::path($storecfg, $volid);
            push @$vollist, $volid;

            $is_rbd = ($path =~ m/^rbd:/) ? 1 : 0;

            # Determine format: explicit > storage metadata. Do not silently
            # fall back to raw: passing a qcow2 linked clone to QEMU as raw can
            # corrupt it as soon as the guest writes to the disk.
            $format = _managed_volume_format(
                $storecfg, $volid, $drive->{format}, $is_rbd,
            );
        }

        # Build -drive line. QEMU escapes literal commas in option values by
        # doubling them; this is applied after storage-path decisions above.
        my $qemu_path = $path;
        $qemu_path =~ s/,/,,/g;
        my $drive_cmd;
        if ($is_rbd) {
            # RBD uses its own driver, path is the rbd: URI
            $drive_cmd = "file=$qemu_path,id=drive-$ds,if=none,format=rbd";
        } else {
            $drive_cmd = "file=$qemu_path,id=drive-$ds,if=none";
            $drive_cmd .= ",format=$format" if $format;
        }

        # Cache: use cache=none for block devices and direct-IO capable storage
        my $cache_direct = 0;
        if ($scfg) {
            $cache_direct = PVE::QemuServer::Drive::drive_uses_cache_direct($drive, $scfg);
        } elsif (-b $path || $is_rbd) {
            # Block device or RBD — always direct
            $cache_direct = 1;
        }
        $drive_cmd .= ",cache=none" if $cache_direct && !$drive->{cache};
        $drive_cmd .= ",cache=$drive->{cache}" if $drive->{cache};

        # AIO backend
        if ($scfg) {
            my $aio = PVE::QemuServer::Drive::aio_cmdline_option($scfg, $drive, $cache_direct);
            $drive_cmd .= ",aio=$aio";
        } elsif ($cache_direct) {
            # Default: io_uring if available, native otherwise
            my $aio = (-e '/sys/module/io_uring') ? 'io_uring' : 'native';
            $drive_cmd .= ",aio=$aio";
        }

        # Preserve the configured write protection and optical-media semantics.
        $drive_cmd .= ",readonly=on" if $drive->{ro} || ($drive->{media} // '') eq 'cdrom';
        $drive_cmd .= ",detect-zeroes=on";

        # Throttling
        foreach my $type (['', '-total'], [_rd => '-read'], [_wr => '-write']) {
            my ($dir, $qmpname) = @$type;
            if (my $v = $drive->{"mbps$dir"}) {
                $drive_cmd .= ",throttling.bps$qmpname=" . int($v * 1024 * 1024);
            }
            if (my $v = $drive->{"iops$dir"}) {
                $drive_cmd .= ",throttling.iops$qmpname=$v";
            }
        }

        push @$cmd, '-drive', $drive_cmd;
        if ($is_netbsd) {
            push @$cmd, '-device', "virtio-blk-device,drive=drive-$ds";
        } else {
            push @$cmd, '-device', "virtio-blk-pci-non-transitional,drive=drive-$ds";
        }
    }

    # ── Network ──────────────────────────────────────────────────
    # Use virtio-net-pci-non-transitional (virtio-mmio
    for (my $i = 0; $i < 6; $i++) {
        my $netkey = "net$i";
        next if !$conf->{$netkey};

        my $net = PVE::QemuServer::Network::parse_net($conf->{$netkey});
        next if !$net;

        my $tapname = "tap${vmid}i${i}";
        my $netdev_cmd = "tap,id=netdev$i,ifname=$tapname";
        $netdev_cmd .= ",script=/usr/libexec/qemu-server/pve-bridge";
        $netdev_cmd .= ",downscript=/usr/libexec/qemu-server/pve-bridgedown";
        push @$cmd, '-netdev', $netdev_cmd;

        my $device_type = $is_netbsd ? 'virtio-net-device' : 'virtio-net-pci-non-transitional';
        my $device_cmd = "$device_type,netdev=netdev$i";
        $device_cmd .= ",mac=$net->{macaddr}" if $net->{macaddr};
        push @$cmd, '-device', $device_cmd;
    }

    # ── vsock (host↔guest fast communication) ──────────────────
    # vsock provides a direct socket channel between host and guest
    # without requiring networking. CID is vmid + 1000 to avoid conflicts.
    # Guest uses: socat - VSOCK-CONNECT:2:<port>  (CID 2 = host)
    # Host uses:  socat - VSOCK-CONNECT:<cid>:<port>
    if (!$is_netbsd && -e '/dev/vhost-vsock') {
        my $cid = $vmid + 1000;  # unique CID per VM
        push @$cmd, '-device', "vhost-vsock-pci-non-transitional,guest-cid=$cid";
    }

    # ── 9p filesystem sharing (QEMU built-in, no daemon needed) ────
    # Check for the per-VM 9p share config below $RUNTIME_DIR.
    # Each line: <tag> <host-path> [security_model]
    # Guest mounts with: mount -t 9p <tag> /mnt/<tag> -o trans=virtio,version=9p2000.L
    my $ninep_conf = "$RUNTIME_DIR/${vmid}-9p.conf";
    if (-f $ninep_conf || -l $ninep_conf) {
        die "9p/virtiofs require PCIe and are unsupported in NetBSD mode\n" if $is_netbsd;
        die "9p config $ninep_conf must not be a symbolic link\n" if -l $ninep_conf;
        my $ninep_id = 0;
        my %seen_tag;
        open(my $fh, '<', $ninep_conf) or die "Cannot read $ninep_conf: $!\n";
        while (my $line = <$fh>) {
            chomp $line;
            next if $line =~ /^\s*#/ || $line =~ /^\s*$/;
            my ($tag, $path, $secmodel) =
                $line =~ /\A\s*(\S+)\s+(\S+)(?:\s+(\S+))?\s*\z/;
            $secmodel //= 'mapped-xattr';
            if (defined($tag) && length($tag) > 31) {
                die "invalid 9p mount tag '$tag': must be 1-31 characters\n";
            }
            if (!defined($tag)
                || $tag !~ /\A[A-Za-z0-9_.-]{1,31}\z/
                || $secmodel !~ /\A(?:mapped(?:-xattr|-file)?|passthrough|none)\z/
                || $path !~ m{\A/\S*\z}
                || $path =~ /[\x00-\x1f\x7f]/
                || !-d $path) {
                warn "Skipping malformed 9p share line in $ninep_conf: $line\n";
                next;
            }
            die "duplicate 9p mount tag '$tag'\n" if $seen_tag{$tag}++;
            my $qemu_path = $path;
            $qemu_path =~ s/,/,,/g;
            push @$cmd, '-fsdev', "local,id=fsdev${ninep_id},path=${qemu_path},security_model=${secmodel}";
            push @$cmd, '-device', "virtio-9p-pci-non-transitional,fsdev=fsdev${ninep_id},mount_tag=${tag}";
            $ninep_id++;
        }
        close($fh) or die "Cannot close $ninep_conf: $!\n";
    }

    # ── virtiofs (shared host directories via virtiofsd) ──────────
    # Higher performance than 9p but requires virtiofsd daemon.
    # Guest mounts with: mount -t virtiofs shared /mnt/shared
    if ($has_virtiofs) {
        push @$cmd, '-chardev', "socket,id=virtiofs0,path=$virtiofs_socket";
        push @$cmd, '-device', 'vhost-user-fs-pci,queue-size=1024,chardev=virtiofs0,tag=shared';
        push @$cmd, '-object', "memory-backend-memfd,id=mem,size=${base_memory}M,share=on";
        push @$cmd, '-numa', 'node,memdev=mem';
    }

    # Kernel/initrd/cmdline arguments are parsed and normalized during
    # validation, then appended exactly once here.
    push @$cmd, @$kernel_args;

    return wantarray ? ($cmd, $vollist) : $cmd;
}

1;

__END__

=head1 EXAMPLES

Create a microvm guest:

  qm create 900 --machine microvm --memory 256 --cores 1 \
    --net0 virtio,bridge=vmbr0 \
    --scsi0 local-lvm:8 \
    --args '-kernel /usr/share/pve-microvm/vmlinuz -append "console=ttyS0 root=/dev/vda rw"'

  qm start 900
  qm terminal 900

=head1 LIMITATIONS

- No VGA/display (serial console only)
- No PCI passthrough
- No USB devices
- No UEFI/Secure Boot
- No ACPI on NetBSD guests; Linux guests use ACPI with the PCIe microvm profile
- Direct kernel boot only (no UEFI firmware boot)
- Optical and cloud-init drives are exposed read-only through virtio-blk

=cut
