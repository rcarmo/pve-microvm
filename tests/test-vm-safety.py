#!/usr/bin/env python3
"""Exercise the guest lifecycle CLIs and native-lock cleanup without a PVE host."""
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
if not os.environ.get('PVE_MICROVM_RUN_DIR'):
    raise SystemExit(subprocess.run(['bash', str(ROOT / 'tools/pve-microvm-env.sh'),
                                    '--exec', 'tests', sys.executable, *sys.argv]).returncode)

with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp)
    mock = work / 'mock'
    mock.write_text(r'''#!/bin/bash
set -eu
cmd=${0##*/}
printf '%s %s\n' "$cmd" "$*" >> "$CALLS"
case "$cmd $1" in
'pvesh get')
    [[ $2 = /cluster/nextid ]] || exit 99
    case $MODE in
        occupied|inventory-failed) exit 1 ;;
        bad-allocation) echo '123 trailing data' ;;
        *) echo 123 ;;
    esac ;;
'qm config')
    [[ $MODE != no-template || -f $TEMPLATE_CREATED ]] || exit 1
    echo 'machine: microvm'
    case $MODE in
        matching-image) echo 'description: OCI source: alpine:latest' ;;
        other-image) echo 'description: OCI source: debian:stable' ;;
    esac
    if [[ $MODE = foreign-template ]]; then echo 'template: 0'; else echo 'template: 1'; fi ;;
'qm create'|'qm clone')
    [[ $MODE != create-failed && $MODE != clone-failed ]] || exit 44
    while [[ $# -gt 1 && $1 != --name ]]; do shift; done
    [[ $1 = --name ]] || exit 99
    printf '%s' "$2" > "$GUEST_NAME" ;;
'qm set') exit 47 ;;
'pve-microvm-template --trust-image')
    [[ $MODE = no-template ]] || exit 98
    : > "$TEMPLATE_CREATED" ;;
'file -L') echo 'statically linked' ;;
'mktemp -d') exit 47 ;; # Stop the benchmark before constructing a rootfs.
*) exit 99 ;;
esac
''')
    mock.chmod(0o755)
    mock_kernel = work / 'vmlinuz'
    mock_kernel.write_text('kernel')
    mock_initrd = work / 'initrd'
    mock_initrd.write_text('initrd')
    (work / 'busybox').symlink_to(mock)
    (work / 'file').symlink_to(mock)
    for cmd in ('pvesh', 'qm', 'mktemp', 'skopeo', 'umoci', 'qemu-img', 'socat', 'mkfs.ext4', 'findmnt', 'mount', 'pve-microvm-template'):
        (work / cmd).symlink_to(mock)
    pve = work / 'PVE/API2'
    pve.mkdir(parents=True)
    (work / 'PVE/Storage.pm').write_text(r'''package PVE::Storage;
use strict;
use warnings;
sub config { return {}; }
sub storage_check_enabled { return {content => {images => 1}}; }
sub storage_info { return {$_[2] => {enabled => 1, active => 1}}; }
1;
''')
    (pve / 'Qemu.pm').write_text(r'''package PVE::API2::Qemu;
use strict;
use warnings;
our $locked;
our $stopped;
sub event {
    die "operation outside config lock\n" unless $locked;
    open my $log, '>>', $ENV{CALLS} or die $!;
    print {$log} "$_[0]\n";
}
sub PVE::RPCEnvironment::setup_default_cli_env { }
sub PVE::QemuConfig::lock_config {
    my ($class, $vmid, $code) = @_;
    die "wrong lock ID\n" unless $vmid eq '123';
    local $locked = 1;
    event('lock');
    $code->();
}
sub PVE::QemuConfig::load_config {
    event('load');
    die "config unavailable\n" if $ENV{MODE} eq 'unreadable';
    open my $file, '<', $ENV{GUEST_NAME} or die $!;
    my $name = <$file>;
    return { name => $ENV{MODE} eq 'reassigned' ? 'real-workload' : $name,
             template => $ENV{MODE} eq 'converted' };
}
sub PVE::QemuConfig::check_lock { die "VM locked\n" if $ENV{MODE} eq 'locked'; }
sub PVE::QemuConfig::check_protection { die "VM protected\n" if $ENV{MODE} eq 'protected'; }
sub PVE::HA::Config::service_is_configured { return $ENV{MODE} eq 'ha'; }
sub PVE::ReplicationConfig::new { return bless {}, $_[0]; }
sub PVE::ReplicationConfig::check_for_existing_jobs { die "replication\n" if $ENV{MODE} eq 'replicated'; }
sub PVE::Storage::config { return {}; }
sub PVE::QemuServer::check_running { return !$stopped; }
sub PVE::QemuServer::vm_stop { event('stop'); $stopped = $ENV{MODE} ne 'still-running'; }
sub PVE::GuestID::register_used_id { event('registry'); }
sub PVE::QemuServer::destroy_vm {
    die "must not skip lock or purge unreferenced disks\n" if $_[2] || $_[4];
    die "must reserve id until cleanup ends\n" unless $_[3]->{lock} eq 'destroyed';
    event('destroy');
}
sub PVE::AccessControl::remove_vm_access { event('acl'); }
sub PVE::Firewall::remove_vmfw_conf { event('firewall'); }
sub PVE::QemuConfig::destroy_config { event('release-id'); }
1;
''')
    events = work / 'events'
    guest_name = work / 'guest-name'
    env = dict(os.environ, PATH=f'{work}:{os.environ["PATH"]}',
               PERL5LIB=str(work), CALLS=str(events), GUEST_NAME=str(guest_name),
               TEMPLATE_CREATED=str(work / "new-template"),
               PVE_MICROVM_KERNEL=str(mock_kernel), PVE_MICROVM_INITRD=str(mock_initrd))

    def run(tool, mode, *args):
        events.unlink(missing_ok=True)
        guest_name.unlink(missing_ok=True)
        (work / "new-template").unlink(missing_ok=True)
        result = subprocess.run(['bash', str(ROOT / 'tools' / tool), *args],
                                cwd=ROOT, env=dict(env, MODE=mode),
                                capture_output=True, text=True, timeout=60)
        return result, events.read_text().splitlines() if events.exists() else []

    for tool, args in [('pve-microvm-template', ('--trust-image', '--vmid', '123')),
                       ('pve-microvm-template', ('--trust-image', '--vmid', '123', '--refresh')),
                       ('build-exo-template.sh', ('--trust-image', '--vmid', '123')),
                       ('pve-microvm-bench', ('--vmid', '123', '--storage', 'pool')),
                       ('pve-microvm-bench', ('123', 'pool'))]:
        for mode in ('occupied', 'inventory-failed'):
            result, calls = run(tool, mode, *args)
            assert result.returncode != 0 and 'is free' in result.stderr, (tool, result.stderr)
            assert calls == ['pvesh get /cluster/nextid --vmid 123 --output-format json'], (tool, calls)
    for args in [('--vmid', '--storage'), ('--storage',), ('--vmid', '12 3'), ('123', 'pool', 'extra')]:
        result, calls = run('pve-microvm-bench', 'ok', *args)
        assert result.returncode != 0 and not calls, (args, calls, result.stderr)

    for args in [('--vmid', '123', '--storage', 'pool'), ('123', 'pool')]:
        result, calls = run('pve-microvm-bench', 'create-failed', *args)
        assert result.returncode == 44, result.stderr
        assert 'VMID: 123, Storage: pool' in result.stdout
        assert len([call for call in calls if call.startswith('qm create 123 ')]) == 1 and calls[-1].startswith('qm create 123 '), calls
    result, calls = run('pve-microvm-bench', 'ok', '123', 'pool')
    assert result.returncode == 47 and calls[-8:] == ['lock', 'load', 'stop', 'registry', 'destroy', 'acl', 'firewall', 'release-id'], (result.stderr, calls)
    assert re.fullmatch(r'microvm-bench-[0-9a-f]{32}', guest_name.read_text())

    for profile in ('standard', 'full'):
        result, calls = run('pve-microvm-template', 'ok', '--profile', profile, '--image', 'example.invalid/base:stable')
        assert result.returncode != 0 and 'executes image code as host root' in result.stderr, result.stderr
        assert not calls, calls  # No inventory, pull, unpack, chroot or VM mutation.
    result, calls = run('build-exo-template.sh', 'ok', '--vmid', '9001')
    assert result.returncode != 0 and 'executes image code as host root' in result.stderr, result.stderr
    assert not calls, calls
    result, calls = run('pve-microvm-template', 'occupied', '--profile', 'minimal')
    assert result.returncode != 0 and 'is free' in result.stderr, (result.stderr, calls)
    assert len(calls) == 1 and calls[0].startswith('pvesh get /cluster/nextid '), calls

    for mode in ('matching-image', 'other-image', 'ok'):
        for extra in ((), ('--template', '9001')):
            result, calls = run('pve-microvm-run', mode, *extra, '--image', 'alpine:latest', '--', 'true')
            assert result.returncode != 0 and 'requires a free template ID' in result.stderr, result.stderr
            assert len(calls) == 1 and calls[0].startswith('qm config '), calls
    result, calls = run('pve-microvm-run', 'no-template', '--template', '9001', '--', 'true')
    assert result.returncode != 0 and calls == ['qm config 9001 --current 1'], (result.stderr, calls)
    result, calls = run('pve-microvm-run', 'no-template', '--image', 'alpine:latest', '--', 'true')
    assert result.returncode != 0 and 'requires --trust-image' in result.stderr, result.stderr
    assert len(calls) == 2 and not any('clone' in call for call in calls), calls
    result, calls = run('pve-microvm-run', 'no-template', '--trust-image', '--template', '9001', '--image', 'alpine:latest', '--', 'true')
    assert result.returncode == 47, (result.stderr, calls)
    assert 'pve-microvm-template --trust-image --vmid 9001 --image alpine:latest --storage local-lvm --disk-size 2G' in calls, calls
    assert any(call.startswith('qm clone 9001 123 ') for call in calls), calls
    result, calls = run('pve-microvm-run', 'matching-image', '--template', '9001', '--', 'true')
    assert result.returncode == 47 and any(call.startswith('qm clone 9001 123 ') for call in calls), calls

    for mode in ('foreign-template', 'inventory-failed', 'bad-allocation', 'clone-failed'):
        result, calls = run('pve-microvm-run', mode, '--', 'true')
        assert result.returncode != 0 and 'lock' not in calls, (mode, calls)
        assert not any('9999' in call for call in calls), calls
        assert any(call.startswith('qm clone 9000 123 ') for call in calls) == (mode == 'clone-failed'), calls
    result, calls = run('pve-microvm-run', 'ok', '--', 'true')
    assert result.returncode == 47 and calls[-8:] == ['lock', 'load', 'stop', 'registry', 'destroy', 'acl', 'firewall', 'release-id'], (result.stderr, calls)
    assert re.fullmatch(r'microvm-run-[0-9a-f]{32}', guest_name.read_text())
    for mode in ('reassigned', 'unreadable', 'converted', 'protected', 'locked', 'ha', 'replicated', 'still-running'):
        result, calls = run('pve-microvm-run', mode, '--', 'true')
        assert result.returncode == 47 and 'automatic cleanup failed' in result.stderr, (mode, result.stderr, calls)
        allowed = ['lock', 'load', 'stop'] if mode == 'still-running' else ['lock', 'load']
        assert calls[calls.index('lock'):] == allowed, (mode, calls)

print('VM lifecycle: occupied IDs, failed reservations, native-lock cleanup and replaced/protected guests verified')
