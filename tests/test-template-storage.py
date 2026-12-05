#!/usr/bin/env python3
"""Run actual storage/import helpers against an isolated PVE mock."""
from pathlib import Path
import os
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
if not os.environ.get('PVE_MICROVM_RUN_DIR'):
    raise SystemExit(subprocess.run(['bash', str(ROOT / 'tools/pve-microvm-env.sh'),
                                    '--exec', 'tests', sys.executable, *sys.argv]).returncode)
os.chdir(ROOT)
script = (ROOT / 'tools/pve-microvm-template').read_text()
helpers = script[script.index('validate_template_storage() {'):script.index('# Allow the network/package policy helpers')]
assert (script.index('pve_microvm_require_free_id "$TEMPLATE_VMID"')
        < script.index('validate_template_storage || die', script.index('# Refuse unusable storage'))
        < script.index('log "Creating microvm template from'))
assert script.count('$(qm importdisk ') == 1
assert script.count('    import_template_disk ') == 4
assert 'import_template_disk "$QCOW2" --format qcow2' in script
assert '|| echo "$STORAGE:vm-' not in script

with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp)
    (work / 'PVE').mkdir()
    (work / 'PVE/Storage.pm').write_text(r'''package PVE::Storage;
use strict; use warnings;
sub config { return {}; }
sub storage_check_enabled {
 my ($cfg,$sid)=@_;
 die "missing store\n" if $sid eq 'missing';
 die "storage is disabled\n" if $sid eq 'disabled';
 die "unavailable on node\n" if $sid eq 'other-node';
 return {content=>{images=>($sid ne 'backup')}};
}
sub storage_info { my ($cfg,$content,$sid)=@_;return {$sid=>{enabled=>1,active=>($sid ne 'inactive')}}; }
sub parse_volume_id { return split /:/,$_[0],2; }
sub parse_volname {
 my ($cfg,$volid)=@_;
 my (undef, $name) = parse_volume_id($volid);
 # Directory storage takes the owner from the directory in the volname.
 my ($owner) = $name =~ m{^(\d+)/};
 ($owner) = $name =~ /^vm-(\d+)/ if !defined($owner);
 return ($ENV{MOCK_TYPE}, $name, $owner, undef, undef, undef, $ENV{MOCK_FORMAT});
}
sub storage_config { return {type => $ENV{MOCK_PLUGIN}}; }
our $active = $ENV{MOCK_ACTIVE};
# Model the block-device file test without creating or touching host devices.
sub path { return bless {}, 'MockPath'; }
{
 package MockPath;
 use overload '-X' => sub { $PVE::Storage::active },
     '""' => sub { '/nonexistent/mock-volume' }, fallback => 1;
}
sub record {
 open my $log, '>>', $ENV{MOCK_CALLS} or die $!;
 print {$log} "$_[0]\n";
}
sub activate_volumes {
 record("activate $_[1]->[0]");
 die "activation failed before device\n" if $ENV{MOCK_ACT_FAIL} eq 'before';
 $active = 1;
 die "activation failed after device\n" if $ENV{MOCK_ACT_FAIL} eq 'after';
}
sub deactivate_volumes {
 record("deactivate $_[1]->[0]");
 die "deactivation failed\n" if $ENV{MOCK_DEACT_FAIL};
 $active = 0;
}
sub volume_size_info {
 die "qcow2 device is inactive\n"
     if $ENV{MOCK_PLUGIN} eq 'lvm' && $ENV{MOCK_FORMAT} eq 'qcow2' && !$active;
 die "qcow2 metadata read failed\n" if $ENV{MOCK_READ_ERROR};
 return $ENV{MOCK_EMPTY} ? 0 : 1048576;
}
1;
''')
    env = dict(os.environ, PERL5LIB=str(work))
    prefix = r'''
set -euo pipefail
source tools/lib/vm-safety.sh
STORAGE=${MOCK_STORAGE:-pool}
TEMPLATE_VMID=9000
PROG=test
log() { :; }
die() { echo "$*" >&2; exit 1; }
qm() {
 printf '%s\n' "$*" >> "$MOCK_CALLS"
 case "$1" in
 config)
  if [ -f "$MOCK_STATE" ]; then
   case "$MOCK_MODE" in
    absent) echo 'unused2: pool:vm-9000-disk-6';;
    ambiguous) printf 'unused2: pool:vm-9000-disk-6\nunused0: pool:vm-9000-disk-1\nunused1: pool:vm-9000-disk-2\n';;
    other-store) printf 'unused2: pool:vm-9000-disk-6\nunused0: other:vm-9000-disk-0\n';;
    other-vm) printf 'unused2: pool:vm-9000-disk-6\nunused0: pool:vm-9001-disk-0\n';;
    no-owner) printf 'unused2: pool:vm-9000-disk-6\nunused0: pool:unknown-disk\n';;
    dir|dir-other-vm)
      local dir=9000
      [ "$MOCK_MODE" = dir ] || dir=9001
      printf 'unused2: pool:vm-9000-disk-6\nunused4: pool:%s/vm-9000-disk-7.qcow2\n' "$dir";;
    changed) echo 'unused4: pool:vm-9000-disk-8';;
    attached)
      if [ -f "$MOCK_ATTACHED" ]; then echo 'scsi0: pool:vm-9000-disk-7,size=1G';
      else echo 'unused4: pool:vm-9000-disk-7'; fi;;
    *) printf 'unused2: pool:vm-9000-disk-6\nunused4: pool:vm-9000-disk-7\n';;
   esac
  else
   if [ "$MOCK_MODE" = changed ]; then echo 'unused4: pool:vm-9000-disk-6';
   elif [ "$MOCK_MODE" = attached ]; then echo 'name: fixture';
   else echo 'unused2: pool:vm-9000-disk-6'; fi
  fi;;
 importdisk)
  [ "$MOCK_MODE" != failed ] || { echo 'real import failure: storage disappeared' >&2; return 42; }
  touch "$MOCK_STATE"
  echo 'unrecognised/localised progress output';;
 set) touch "$MOCK_ATTACHED";;
 *) return 99;;
 esac
}
'''
    def run(storage='pool', mode='ok', command='import_template_disk fixture.img --format qcow2',
            empty=False, volume_type='images', plugin='dir', disk_format='qcow2',
            read_error=False, active=False, act_fail='', deact_fail=False):
        calls, state, attached = (work / n for n in ('calls', 'state', 'attached'))
        for p in (calls, state, attached):
            p.unlink(missing_ok=True)
        e = dict(env, MOCK_STORAGE=storage, MOCK_MODE=mode, MOCK_CALLS=str(calls),
                 MOCK_STATE=str(state), MOCK_ATTACHED=str(attached), MOCK_TYPE=volume_type,
                 MOCK_PLUGIN=plugin, MOCK_FORMAT=disk_format, MOCK_READ_ERROR=str(int(read_error)),
                 MOCK_ACTIVE=str(int(active)), MOCK_ACT_FAIL=act_fail,
                 MOCK_DEACT_FAIL=str(int(deact_fail)))
        if empty:
            e['MOCK_EMPTY'] = '1'
        result = subprocess.run(['bash', '-c', prefix+helpers+'\n'+command],
                                env=e, capture_output=True, text=True)
        return result, calls.read_text() if calls.exists() else ''
    for storage in ('missing','disabled','other-node','backup','inactive'):
        result, calls = run(storage=storage)
        assert result.returncode != 0 and not calls, (storage, result.stderr, calls)
    result, calls = run()
    assert result.returncode == 0, result.stderr
    assert 'importdisk 9000 fixture.img pool --format qcow2' in calls
    result, _ = run(mode='dir', volume_type='vm-vol', command=(
        'import_template_disk fixture.img --format qcow2; '
        'test "$IMPORT_VOLID" = pool:9000/vm-9000-disk-7.qcow2'))
    assert result.returncode == 0, result.stderr
    import_and_attach = 'import_template_disk fixture.img; attach_template_disk scsi0'
    for volume_type in ('ct-vol', 'vm-state', 'iso', ''):
        result, calls = run(mode='dir', volume_type=volume_type, command=import_and_attach)
        assert result.returncode != 0 and 'not a disk owned' in result.stderr, (volume_type, result.stderr)
        assert 'set ' not in calls
    failures = {
        'failed': 'real import failure: storage disappeared',
        'absent': 'did not register exactly one new unused volume',
        'ambiguous': 'did not register exactly one new unused volume',
        'other-store': 'on unexpected storage',
        'other-vm': 'not a disk owned',
        'no-owner': 'not a disk owned',
        'dir-other-vm': 'not a disk owned',
        'changed': 'changed a pre-existing unused volume',
    }
    for mode, error in failures.items():
        result, calls = run(mode=mode, command=import_and_attach, volume_type='vm-vol')
        assert result.returncode != 0 and error in result.stderr and 'set ' not in calls, (mode, result.stderr)
    # Import leaves a new LVM qcow2 disk inactive. Verify both import callers
    # use the same activation and cleanup around the size check.
    for command in ('import_template_disk fixture.img',
                    'pve_microvm_import_disk 9000 pool fixture.img'):
        result, calls = run(plugin='lvm', command=command)
        assert result.returncode == 0, result.stderr
        assert calls.splitlines()[-2:] == [
            'activate pool:vm-9000-disk-7', 'deactivate pool:vm-9000-disk-7']
    result, calls = run(plugin='lvm', command=import_and_attach, empty=True)
    assert result.returncode != 0 and 'missing or empty' in result.stderr
    assert 'deactivate pool:vm-9000-disk-7' in calls and 'set ' not in calls
    result, calls = run(plugin='lvm', command=import_and_attach, read_error=True)
    assert result.returncode != 0 and 'qcow2 metadata read failed' in result.stderr
    assert 'deactivate pool:vm-9000-disk-7' in calls and 'set ' not in calls
    result, calls = run(plugin='lvm', mode='other-vm')
    assert result.returncode != 0 and 'activate ' not in calls
    for plugin, disk_format in (('lvm', 'raw'), ('dir', 'qcow2')):
        result, calls = run(plugin=plugin, disk_format=disk_format)
        assert result.returncode == 0 and 'activate ' not in calls, result.stderr
    # Audit edge cases through both actual callers. Preserve activation that
    # predates verification, and fail closed even when cleanup itself fails.
    for command in ('import_template_disk fixture.img',
                    'pve_microvm_import_disk 9000 pool fixture.img'):
        result, calls = run(plugin='lvm', command=command, active=True)
        assert result.returncode == 0 and 'activate ' not in calls, (result.stderr, calls)
        result, calls = run(plugin='lvm', command=command, act_fail='before')
        assert result.returncode != 0 and 'activation failed before device' in result.stderr
        assert 'deactivate ' not in calls
        result, calls = run(plugin='lvm', command=command, act_fail='after')
        assert result.returncode != 0 and 'activation failed after device' in result.stderr
        assert 'deactivate pool:vm-9000-disk-7' in calls
        result, _ = run(plugin='lvm', command=command, deact_fail=True)
        assert result.returncode != 0 and 'deactivation failed' in result.stderr
        result, _ = run(plugin='lvm', command=command, read_error=True, deact_fail=True)
        assert result.returncode != 0 and 'qcow2 metadata read failed' in result.stderr
        assert 'deactivation failed' in result.stderr
    result, _ = run(empty=True)
    assert result.returncode != 0 and 'missing or empty' in result.stderr
    result, calls = run(mode='attached',command='import_template_disk fixture.img; attach_template_disk scsi0; test "$IMPORT_VOLID" = pool:vm-9000-disk-7')
    assert result.returncode == 0 and 'set 9000 --scsi0 pool:vm-9000-disk-7' in calls, result.stderr
    result, _ = run(command='import_template_disk fixture.img; attach_template_disk scsi0')
    assert result.returncode != 0 and 'not attached as scsi0' in result.stderr
print('Template storage preflight, import diagnostics, config-derived volume, ownership/backing and attachment checks passed')
