#!/usr/bin/env perl
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use IO::Socket::UNIX;
use IO::Select;
use IPC::Open3;
use JSON::PP qw(decode_json);
use POSIX qw(:sys_wait_h WNOHANG);
use Symbol qw(gensym);

BEGIN {
    for my $module (qw(
        PVE::QemuServer::Helpers PVE::QemuServer::Machine
        PVE::QemuServer::Drive PVE::QemuServer::Network
        PVE::QemuServer::Agent PVE::Storage PVE::Tools
    )) {
        $INC{join('/', split(/::/, $module)) . '.pm'} = 1;
    }

    package PVE::Tools;
    sub import { }
    sub split_args { return [] }

    package PVE::Storage;
    sub import { }
    sub parse_volume_id { return ('local', $_[0]); }
    sub storage_config { return {}; }
    sub path { die "unexpected managed volume in test"; }
    sub parse_volname { return ('images', $_[1], 0, undef, undef, 0, 'raw'); }

    package PVE::QemuServer::Helpers;
    sub import { }
    sub get_vm_arch { return 'x86_64'; }
    sub get_command_for_arch { return '/usr/bin/qemu-system-x86_64'; }
    sub kvm_version { return '9.2.0'; }
    sub kvm_user_version { return '9.2.0'; }
    sub min_version { return 1; }
    sub qmp_socket { return $main::TMP . "/$_[0]->{id}.$_[0]->{type}"; }
    sub vm_pidfile_name { return $main::TMP . "/$_[0].pid"; }

    package PVE::QemuServer::Machine;
    sub import { }
    sub parse_machine {
        my ($machine) = @_;
        return { type => $1 } if defined($machine) && $machine =~ /\A([A-Za-z0-9_.-]+)/;
        return;
    }

    package PVE::QemuServer::Drive;
    sub import { }
    sub parse_drive {
        my ($id, $text) = @_;
        my $drive = { file => $text, media => 'disk' };
        $drive->{media} = 'cdrom' if $text =~ s/,media=cdrom\z//;
        $drive->{ro} = 1 if $text =~ s/,ro=on\z//;
        $drive->{file} = $text;
        return $drive;
    }
    sub drive_uses_cache_direct { return 0; }
    sub aio_cmdline_option { return 'threads'; }

    package PVE::QemuServer::Network;
    sub import { }
    sub parse_net { return {}; }

    package PVE::QemuServer::Agent;
    sub import { }
    sub parse_guest_agent { return {}; }

    package PVE::QemuServer::CPUConfig;
    our $CUSTOM_MODEL;
    our @CUSTOM_MODEL_REQUESTS;
    sub get_custom_model {
        my ($model) = @_;
        push @CUSTOM_MODEL_REQUESTS, $model;
        return $CUSTOM_MODEL;
    }
}

our $TMP = tempdir('pve-mvm-XXXXXX', DIR => '/tmp', CLEANUP => 1);
require './tools/MicroVM.pm';
$PVE::QemuServer::MicroVM::RUNTIME_DIR = "$TMP/runtime";
make_path($PVE::QemuServer::MicroVM::RUNTIME_DIR);
$PVE::QemuServer::MicroVM::SHIPPED_INITRD = "$TMP/initrd";
open(my $initrd, '>', $PVE::QemuServer::MicroVM::SHIPPED_INITRD)
    or die "cannot create initrd fixture: $!";
print {$initrd} "fixture\n";
close($initrd);

sub conf {
    return {
        machine => 'microvm',
        args => '-kernel /vmlinuz -append "console=ttyS0"',
        memory => 1024,
        kvm => 0,
        @_,
    };
}

sub command_for {
    my ($conf, $options) = @_;
    $options //= {};
    my $cmd = PVE::QemuServer::MicroVM::microvm_config_to_command({}, 987654, $conf, {}, $options);
    return $cmd;
}

sub option_values {
    my ($cmd, $option) = @_;
    my @values;
    for my $i (0 .. $#$cmd - 1) {
        push @values, $cmd->[$i + 1] if $cmd->[$i] eq $option;
    }
    return @values;
}

sub value_after {
    my ($cmd, $option) = @_;
    my @values = option_values($cmd, $option);
    return $values[0];
}

my $unchanged = conf(vmgenid => 'keep-me', smbios1 => 'uuid=keep-me');
my %before = %$unchanged;
PVE::QemuServer::MicroVM::microvm_validate_config($unchanged);
is_deeply($unchanged, \%before, 'validation does not mutate vmgenid, smbios1, or serial0');
ok(grep($_ eq 'socket,id=serial0,path=/var/run/qemu-server/987654.serial0,server=on,wait=off', @{command_for($unchanged)}),
    'serial0 chardev remains unconditional');

for my $option (qw(
    bios tablet spice_enhancements ivshmem hostpci usb hostpci4 usb14 parallel0
    audio2 efidisk1 tpmstate0 rng7
)) {
    my $bad = conf($option => 1);
    eval { PVE::QemuServer::MicroVM::microvm_validate_config($bad); };
    is($@, "option '$option' is not supported with microvm machine type\n",
       "$option is rejected with the stable diagnostic");
}
my $undefined = conf(hostpci99 => undef);
eval { PVE::QemuServer::MicroVM::microvm_validate_config($undefined); };
is($@, '', 'undefined unsupported-key values are tolerated');

for my $value ('-1', '1.5', 'lots') {
    eval { PVE::QemuServer::MicroVM::microvm_validate_config(conf('virtio-mem' => $value)); };
    like($@, qr/virtio-mem must be a non-negative integer/, "virtio-mem '$value' is invalid");
}
for my $value (0, 2, 768) {
    eval { PVE::QemuServer::MicroVM::microvm_validate_config(conf('virtio-mem' => $value)); };
    is($@, '', "aligned virtio-mem $value validates within the available base memory");
}
eval { PVE::QemuServer::MicroVM::microvm_validate_config(conf('virtio-mem' => 1)); };
like($@, qr/aligned to 2 MiB/, 'odd virtio-mem pool is rejected');
eval { PVE::QemuServer::MicroVM::microvm_validate_config(conf('virtio-mem' => 770)); };
like($@, qr/less than 256 MiB of base memory/, 'virtio-mem cannot consume below 256 MiB');

eval { PVE::QemuServer::MicroVM::microvm_validate_config(conf(args => '-append "-kernel fake"')); };
like($@, qr/requires a kernel/, 'option-like text inside -append is not a kernel');
eval { PVE::QemuServer::MicroVM::microvm_validate_config(conf(args => q{-kernel /vmlinuz -append 'unterminated})); };
like($@, qr/unable to parse args: unterminated quote/, 'unbalanced args fail even when PVE::Tools::split_args would return empty');
eval { PVE::QemuServer::MicroVM::microvm_validate_config(conf(args => q{-kernel /vmlinuz -append ""})); };
like($@, qr/unable to parse args: empty argument token/, 'empty argument tokens have a distinct error');

my $shipped = command_for(conf(args => q{"-kernel" "/usr/share/pve-microvm/vmlinuz" -append "console=ttyS0"}));
my @kernel_args = @$shipped;
my ($shipped_kernel_index) = grep { $kernel_args[$_] eq '-kernel' } 0 .. $#kernel_args;
is_deeply([@kernel_args[$shipped_kernel_index .. $shipped_kernel_index + 3]],
          ['-kernel', '/usr/share/pve-microvm/vmlinuz', '-initrd', $PVE::QemuServer::MicroVM::SHIPPED_INITRD],
          'quoted shipped kernel receives the fixture initrd as tokens');
is(value_after($shipped, '-append'), 'reboot=t rdinit=/init console=ttyS0', 'shipped kernel gains reset and initrd options');

for my $case (
    ['-kernel /usr/share/pve-microvm/vmlinuz', 'reboot=t'],
    ['-kernel /usr/share/pve-microvm/vmlinuz -initrd /custom -append "rw -- reboot=init"', 'reboot=t rw -- reboot=init'],
    ['-kernel /usr/share/pve-microvm/vmlinuz -append "rw reboot=acpi"', 'rw reboot=acpi'],
    ['-kernel /vmlinuz -append rw', 'rw'],
    ['-kernel /netbsd -append rw', 'rw'],
) {
    is(value_after(command_for(conf(args => $case->[0])), '-append'), $case->[1], $case->[0]);
}

my $cpu_cmd = command_for(conf(cpu => 'cputype=host,flags=+invtsc;-rdtscp;+aes,hidden=1,hv-vendor-id=PVE_Test'));
is(value_after($cpu_cmd, '-cpu'), 'host,+invtsc,-rdtscp,+aes,kvm=off,hv-vendor-id=PVE_Test',
   'CPU flags, hidden state, and vendor ID are honoured');
for my $case (
    ['x86-64-v2', 'qemu64,+popcnt,+pni,+sse4.1,+sse4.2,+ssse3'],
    ['x86-64-v2-AES', 'qemu64,+aes,+popcnt,+pni,+sse4.1,+sse4.2,+ssse3'],
    ['x86-64-v3', 'qemu64,+aes,+popcnt,+pni,+sse4.1,+sse4.2,+ssse3,+avx,+avx2,+bmi1,+bmi2,+f16c,+fma,+abm,+movbe,+xsave'],
    ['x86-64-v4', 'qemu64,+aes,+popcnt,+pni,+sse4.1,+sse4.2,+ssse3,+avx,+avx2,+bmi1,+bmi2,+f16c,+fma,+abm,+movbe,+xsave,+avx512f,+avx512bw,+avx512cd,+avx512dq,+avx512vl'],
    ['Icelake-Client', 'Icelake-Server'],
    ['Icelake-Client-noTSX', 'Icelake-Server-noTSX'],
) {
    my $alias_cmd = command_for(conf(cpu => $case->[0]));
    is(value_after($alias_cmd, '-cpu'), $case->[1],
       "$case->[0] exactly matches the PVE reported model and flags");
}
for my $case (
    ['flags=+aes,cputype=host', 'host,+aes'],
    ['flags=+aes', 'kvm64,+aes'],
    ['phys-bits=host,flags=+aes', 'kvm64,host-phys-bits=on,+aes'],
    ['phys-bits=42,guest-phys-bits=40,cputype=host', 'host,phys-bits=42,guest-phys-bits=40'],
) {
    is(value_after(command_for(conf(cpu => $case->[0])), '-cpu'), $case->[1],
       "CPU options in arbitrary order: $case->[0]");
}
{
    local $PVE::QemuServer::CPUConfig::CUSTOM_MODEL = {
        'reported-model' => 'Icelake-Server-v2',
        flags => '+aes;+avx',
        hidden => 1,
        'hv-vendor-id' => 'PVE_Base',
    };
    local @PVE::QemuServer::CPUConfig::CUSTOM_MODEL_REQUESTS;
    my $custom_cmd = command_for(conf(cpu => 'custom-local,flags=-avx2'));
    is_deeply(\@PVE::QemuServer::CPUConfig::CUSTOM_MODEL_REQUESTS, ['custom-local'],
              'custom CPU resolver receives the full model name');
    is(value_after($custom_cmd, '-cpu'),
       'Icelake-Server-v2,+aes,+avx,kvm=off,hv-vendor-id=PVE_Base,-avx2',
       'custom CPU hash fields, inherited flags and VM flags are combined');

    my $overridden_cmd = command_for(conf(
        cpu => 'custom-local,hidden=0,hv-vendor-id=PVE_Override,flags=+ssse3',
    ));
    is(value_after($overridden_cmd, '-cpu'),
       'Icelake-Server-v2,+aes,+avx,hv-vendor-id=PVE_Override,+ssse3',
       'explicit hidden and hypervisor vendor options override custom CPU values');
}
is(value_after(command_for(conf()), '-cpu'), undef, 'TCG keeps the no-explicit-CPU default');
my $force_cmd = command_for(conf(cpu => 'host,+bad'), { 'force-cpu' => 'max' });
is(value_after($force_cmd, '-cpu'), 'max', 'force-cpu has priority over config CPU');
for my $bad_cpu ('bad cpu', 'cputype=', 'host,flags=+ok;bad', 'host,unknown=1', 'custom-local') {
    eval { command_for(conf(cpu => $bad_cpu)); };
    like($@, qr/(?:invalid cpu|custom CPU model)/, "CPU configuration '$bad_cpu' fails cleanly");
}

my $named = command_for(conf(name => 'equal=comma,name'));
is(value_after($named, '-name'), 'guest=equal=comma,,name,debug-threads=on',
   'VM name uses explicit guest= and QEMU comma escaping');

my $drive_dir = "$TMP/drives";
make_path($drive_dir);
my @drive_files;
for my $id (qw(scsi0 scsi2 scsi10 virtio0 sata1 ide3)) {
    my $path = "$drive_dir/$id,disk.raw";
    open(my $fh, '>', $path) or die "cannot create $path: $!";
    close($fh);
    push @drive_files, $path;
}
my $drive_cmd = command_for(conf(
    scsi10 => $drive_files[2], scsi2 => $drive_files[1], virtio0 => $drive_files[3],
    sata1 => $drive_files[4], ide3 => $drive_files[5], scsi0 => $drive_files[0],
));
my @drives = option_values($drive_cmd, '-drive');
my @drive_ids = map { /id=drive-([^,]+)/ ? $1 : () } @drives;
is_deeply(\@drive_ids, [qw(scsi0 scsi2 scsi10 virtio0 sata1 ide3)],
          'drives use bus rank and numeric index ordering');
like($drives[0], qr{scsi0,,disk\.raw}, 'drive path commas are doubled for QEMU');

my $share = "$TMP/share,ok";
make_path($share);
(my $escaped_share = $share) =~ s/,/,,/g;
my $ninep_file = "$PVE::QemuServer::MicroVM::RUNTIME_DIR/987654-9p.conf";
sub write_ninep {
    my ($content) = @_;
    open(my $fh, '>', $ninep_file) or die "cannot write $ninep_file: $!";
    print {$fh} $content;
    close($fh);
}
write_ninep("safe-tag $share mapped-xattr\ninvalid,tag $share none\n");
my @warnings;
{
    local $SIG{__WARN__} = sub { push @warnings, @_ };
    my @fsdev = option_values(command_for(conf()), '-fsdev');
    is(scalar @fsdev, 1, 'only one valid 9p share is attached');
    like($fsdev[0], qr{path=\Q$escaped_share\E}, '9p path commas are QEMU-escaped after validation');
    like(join('', @warnings), qr/Skipping malformed 9p share line/, 'malformed 9p shares warn and are skipped');
}
write_ninep("dup $share\ndup $share\n");
eval { command_for(conf()); };
is($@, "duplicate 9p mount tag 'dup'\n", 'duplicate 9p tags are rejected');
write_ninep(('x' x 32) . " $share\n");
eval { command_for(conf()); };
like($@, qr/invalid 9p mount tag.*1-31/, '32-character 9p tags are rejected');
unlink($ninep_file);

# Exercise the open failure from an unprivileged child when running as root.
write_ninep("safe $share\n");
chmod 000, $ninep_file;
my ($open_read, $open_write);
pipe($open_read, $open_write) or die "pipe: $!";
my $child = fork();
die "fork: $!" if !defined($child);
if ($child == 0) {
    close($open_read);
    if ($> == 0) {
        POSIX::setgid(65534);
        POSIX::setuid(65534);
    }
    eval { command_for(conf()); };
    print {$open_write} $@;
    close($open_write);
    exit 0;
}
close($open_write);
my $open_error = do { local $/; <$open_read> // '' };
close($open_read);
waitpid($child, 0);
like($open_error, qr/^Cannot read \Q$ninep_file\E:/, 'failed 9p open dies without reading a bad handle');
chmod 0600, $ninep_file;
unlink($ninep_file);

my $solo_memory = command_for(conf(memory => 1024, 'virtio-mem' => 256));
is(value_after($solo_memory, '-m'), '768M,slots=1,maxmem=1024M', 'virtio-mem uses the actual base RAM size');
ok(grep($_ eq 'memory-backend-ram,id=vmem0,size=256M', @$solo_memory),
   'solo virtio-mem uses anonymous RAM backend');

my $virtiofs_socket_path = "$PVE::QemuServer::MicroVM::RUNTIME_DIR/987654-virtiofs.sock";
unlink($virtiofs_socket_path);
my $listener = IO::Socket::UNIX->new(Type => SOCK_STREAM, Local => $virtiofs_socket_path, Listen => 1)
    or die "cannot create virtiofs fixture socket: $!";
chmod 0700, $virtiofs_socket_path;
my $memory_cmd = command_for(conf(memory => 1024, 'virtio-mem' => 256));
ok(grep($_ eq 'memory-backend-memfd,id=vmem0,size=256M,share=on', @$memory_cmd),
   'virtio-mem hotplug backend is memfd-backed with virtiofs');
ok(!grep($_ =~ /^memory-backend-ram,id=vmem0/, @$memory_cmd),
   'anonymous vmem backend is absent with virtiofs');
ok(grep($_ eq 'memory-backend-memfd,id=mem,size=768M,share=on', @$memory_cmd),
   'virtiofs memfd uses the NUMA/base RAM size');
ok(grep($_ eq 'node,memdev=mem', @$memory_cmd), 'NUMA node points at the matching memfd');

$listener->close();
unlink($virtiofs_socket_path);
my $netbsd = command_for(conf(args => '-kernel /tmp/netbsd-SMOL -append "console=ttyS0"'));
my $netbsd_machine = value_after($netbsd, '-M');
like($netbsd_machine, qr/acpi=off/, 'NetBSD microvm machine disables ACPI');
unlike($netbsd_machine, qr/pcie=on/, 'NetBSD microvm machine has no PCI bus');
ok(grep($_ eq 'virtio-balloon-device,id=balloon0,free-page-reporting=on,deflate-on-oom=on', @$netbsd),
   'NetBSD receives the MMIO balloon device');
ok(!grep(/vhost-vsock-pci/, @$netbsd), 'NetBSD skips the PCI-only vsock device');
eval { command_for(conf(args => '-kernel /tmp/netbsd-SMOL', 'virtio-mem' => 2)); };
like($@, qr/requires PCIe.*NetBSD/, 'NetBSD rejects virtio-mem');
write_ninep("safe $share\n");
eval { command_for(conf(args => '-kernel /tmp/netbsd-SMOL')); };
like($@, qr/require PCIe.*NetBSD/, 'NetBSD rejects 9p');
unlink($ninep_file);

sub find_program {
    my ($name) = @_;
    for my $dir (split(/:/, $ENV{PATH} // '')) {
        my $path = "$dir/$name";
        return $path if -x $path && !-d $path;
    }
    return;
}

sub qmp_probe {
    my ($qemu, @extra) = @_;
    my @argv = (
        $qemu, '-accel', 'tcg', '-S', '-display', 'none', '-nodefaults', '-qmp', 'stdio', @extra,
    );
    my ($out, $in);
    my $err = gensym;
    my $pid = open3($in, $out, $err, @argv);
    my $selector = IO::Select->new($out, $err);
    my ($stdout, $stderr) = ('', '');
    my @responses;
    my $greeting = 0;
    my $deadline = time() + 15;
    my $sent_capabilities = 0;
    my $sent_query = 0;
    my $sent_quit = 0;
    while (time() < $deadline) {
        for my $fh ($selector->can_read(0.25)) {
            my $buf = '';
            my $n = sysread($fh, $buf, 8192);
            if (!defined($n)) {
                die "QMP read failed: $!";
            } elsif ($n == 0) {
                $selector->remove($fh);
                close($fh);
            } elsif (fileno($fh) == fileno($out)) {
                $stdout .= $buf;
                while ($stdout =~ s/^(.*\n)//) {
                    my $line = $1;
                    eval {
                        my $event = decode_json($line);
                        $greeting = 1 if exists($event->{QMP});
                        push @responses, $event if exists($event->{return});
                    };
                }
            } else {
                $stderr .= $buf;
            }
        }
        if ($greeting && !$sent_capabilities) {
            print {$in} qq|{"execute":"qmp_capabilities","id":"cap"}\n|;
            $sent_capabilities = 1;
        }
        if (grep { ($_->{id} // '') eq 'cap' } @responses) {
            if (!$sent_query) {
                print {$in} qq|{"execute":"query-status","id":"status"}\n|;
                $sent_query = 1;
            }
        }
        if (grep { ($_->{id} // '') eq 'status' } @responses) {
            if (!$sent_quit) {
                print {$in} qq|{"execute":"quit","id":"quit"}\n|;
                $sent_quit = 1;
            }
        }
        last if $sent_quit && grep { ($_->{id} // '') eq 'quit' } @responses;
        my $done = waitpid($pid, WNOHANG);
        last if $done == $pid;
    }
    close($in) if $in;
    my $still_running = waitpid($pid, WNOHANG);
    if ($still_running != $pid && time() >= $deadline) {
        kill 'KILL', $pid;
        waitpid($pid, 0);
        die "QEMU QMP probe timed out; stderr=$stderr stdout=$stdout command=@argv\n";
    }
    waitpid($pid, 0) if $still_running != $pid;
    my $status = $?;
    my ($status_response) = grep { ($_->{id} // '') eq 'status' } @responses;
    die "QEMU QMP failed status=$status stderr=$stderr stdout=$stdout command=@argv\n"
        if $status != 0 || !defined($status_response);
    is($status_response->{return}{status}, 'prelaunch', 'QMP reports paused prelaunch state');
}

my $qemu = find_program('qemu-system-x86_64');
my ($mock_in, $mock_out, $mock_err, $mock_pid);
if ($qemu) {
    $mock_err = gensym;
    my $server = <<'PYTHON';
import array, os, socket, struct, sys
path = sys.argv[1]
log = open(sys.argv[2], 'a', buffering=1)
sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
sock.bind(path)
sock.listen(1)
print('ready', flush=True)
conn, _ = sock.accept()
features = (1 << 30) | (1 << 32) | (1 << 28) | (1 << 29)
while True:
    header = b''
    fds = []
    while len(header) < 12:
        data, anc, _, _ = conn.recvmsg(12 - len(header), socket.CMSG_SPACE(32 * 4))
        if not data:
            raise SystemExit(0)
        header += data
        for level, kind, value in anc:
            if level == socket.SOL_SOCKET and kind == socket.SCM_RIGHTS:
                fds.extend(array.array('i', value))
    request, flags, size = struct.unpack('=III', header)
    print(f'request={request} flags={flags} size={size}', file=log)
    payload = b''
    while len(payload) < size:
        data = conn.recv(size - len(payload))
        if not data:
            raise SystemExit(0)
        payload += data
    reply = None
    if request == 1:                 # VHOST_USER_GET_FEATURES
        reply = struct.pack('=Q', features)
    elif request == 15:              # VHOST_USER_GET_PROTOCOL_FEATURES
        reply = struct.pack('=Q', 1 << 3)  # REPLY_ACK only
    elif request == 17:              # VHOST_USER_GET_QUEUE_NUM
        reply = struct.pack('=Q', 1024)
    elif request == 11:              # VHOST_USER_GET_VRING_BASE
        reply = struct.pack('=II', 0, 0)
    elif flags & 0x8:                # VHOST_USER_NEED_REPLY_MASK
        reply = struct.pack('=Q', 0)
    if reply is not None:
        conn.sendall(struct.pack('=III', request, 0x5, len(reply)) + reply)
    for fd in fds:
        os.close(fd)
PYTHON
    $mock_pid = open3($mock_in, $mock_out, $mock_err, 'python3', '-u', '-c', $server,
                      $virtiofs_socket_path, "$TMP/virtiofs-mock.log");
    my $ready = <$mock_out> // '';
    die "virtiofs mock server failed to start\n" if $ready !~ /^ready/;
}
SKIP: {
    skip 'qemu-system-x86_64 is not installed', 4 if !$qemu;

    sub selected_args {
        my ($cmd, $allowed_re) = @_;
        my @out;
        for (my $i = 0; $i < @$cmd; $i++) {
            next if $cmd->[$i] !~ $allowed_re;
            push @out, $cmd->[$i], $cmd->[$i + 1];
            $i++;
        }
        return @out;
    }

    my @named = selected_args($named, qr/^-(?:name|M)$/);
    eval { qmp_probe($qemu, @named); };
    is($@, '', 'real QEMU accepts guest= with equals and comma in the VM name')
        or diag($@);

    my @solo = selected_args($solo_memory, qr/^-(?:M|m|object|device)$/);
    # Keep only memory/virtio-mem devices; the balloon is tested separately.
    my @filtered_solo;
    for (my $i = 0; $i < @solo; $i += 2) {
        next if $solo[$i] eq '-device' && $solo[$i + 1] !~ /^virtio-mem-pci/;
        push @filtered_solo, @solo[$i, $i + 1];
    }
    eval { qmp_probe($qemu, @filtered_solo); };
    is($@, '', 'real QEMU accepts aligned solo virtio-mem') or diag($@);

    my @shared;
    my @candidate = selected_args($memory_cmd, qr/^-(?:M|m|object|device|numa|chardev)$/);
    for (my $i = 0; $i < @candidate; $i += 2) {
        next if $candidate[$i] eq '-chardev'
            && $candidate[$i + 1] !~ /^socket,id=virtiofs0,/;
        next if $candidate[$i] eq '-device'
            && $candidate[$i + 1] !~ /^(?:virtio-mem-pci|vhost-user-fs-pci)/;
        push @shared, @candidate[$i, $i + 1];
    }
    eval { qmp_probe($qemu, @shared); };
    my $shared_error = $@;
    my $mock_log = '';
    if (open(my $log_fh, '<', "$TMP/virtiofs-mock.log")) {
        local $/;
        $mock_log = <$log_fh> // '';
        close($log_fh);
    }
    is($shared_error, '', 'real QEMU accepts virtio-mem memfd backend with virtiofs NUMA layout')
        or diag("$shared_error\nmock log: $mock_log");

    my @netbsd_args = selected_args($netbsd, qr/^-(?:M|m|object|device)$/);
    my @netbsd_filtered;
    for (my $i = 0; $i < @netbsd_args; $i += 2) {
        next if $netbsd_args[$i] eq '-device'
            && $netbsd_args[$i + 1] !~ /^virtio-balloon-device/;
        push @netbsd_filtered, @netbsd_args[$i, $i + 1];
    }
    eval { qmp_probe($qemu, @netbsd_filtered); };
    is($@, '', 'real QEMU accepts NetBSD MMIO balloon with a no-PCI machine') or diag($@);
}

if ($mock_pid) {
    kill 'TERM', $mock_pid;
    waitpid($mock_pid, 0);
}
unlink($virtiofs_socket_path);
done_testing();
