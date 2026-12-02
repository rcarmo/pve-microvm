#!/usr/bin/env python3
"""Execute the installed BlockJob transform and mirror dispatch without PVE."""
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
patcher = (ROOT / 'tools/pve-microvm-patch').read_text()
code = patcher.split("<< 'PATCHBLOCKJOB'\n", 1)[1].split('\nPATCHBLOCKJOB', 1)[0]
original = '''package PVE::QemuServer::BlockJob;
use strict;
use warnings;
sub mirror {
    my ($source, $dest, $jobs, $completion, $options) = @_;
    my $machine_type = PVE::QemuServer::Machine::get_current_qemu_machine($source->{vmid});
    if (PVE::QemuServer::Machine::is_machine_version_at_least($machine_type, 10, 0)) {
        blockdev_mirror($source, $dest, $jobs, $completion, $options);
    } else {
        my $drive_id = PVE::QemuServer::Drive::get_drive_id($source->{drive});
        qemu_drive_mirror(
            $source->{vmid}, $drive_id, $dest->{volid}, $dest->{vmid},
            $dest->{'zero-initialized'}, $jobs, $completion,
            $options->{'guest-agent'}, $options->{bwlimit}, $source->{bitmap},
        );
    }
}
1;
'''
with tempfile.TemporaryDirectory() as tmp:
    path = Path(tmp) / 'BlockJob.pm'
    transform = re.sub(r'^path = .*$', f'path = {str(path)!r}', code, flags=re.M)
    def apply(text, check=False):
        path.write_text(text)
        result = subprocess.run(['python3', '-c', transform, *(['--check'] if check else [])],
                                capture_output=True, text=True)
        return result, path.read_text()
    result, untouched = apply(original, check=True)
    assert result.returncode == 0 and untouched == original
    result, patched = apply(original)
    assert result.returncode == 0
    result, twice = apply(patched)
    assert result.returncode == 0 and twice == patched
    manual = original.replace('if (PVE::', "if ($machine_type ne 'microvm' && PVE::", 1)
    result, normalised = apply(manual)
    assert result.returncode == 0 and normalised == patched
    for bad in (original.replace('sub mirror {', 'sub another {'),
                original.replace('10, 0', '11, 0'),
                original.replace('        qemu_drive_mirror(', '        incompatible_mirror('),
                original + original):
        result, unchanged = apply(bad)
        assert result.returncode != 0 and unchanged == bad
    # Run the actual patched mirror subroutine with version-parser and mirror stubs.
    # The parser dies for any unversioned machine; only exact microvm may bypass it.
    path.write_text(patched)
    perl = '''
use strict; use warnings; use Test::More;
package PVE::QemuServer::Machine;
our $machine; our $calls = 0;
sub get_current_qemu_machine { return $machine; }
sub is_machine_version_at_least {
    $calls++;
    die "unable to parse machine version" unless $_[0] =~ /-(\\d+)\\.(\\d+)/;
    return $1 >= 10;
}
package PVE::QemuServer::Drive;
sub get_drive_id { return "drive-$_[0]"; }
package PVE::QemuServer::BlockJob;
our @drive_args; our @block_args;
sub blockdev_mirror { @block_args = @_; }
sub qemu_drive_mirror { @drive_args = @_; }
package main;
require $ARGV[0];
my $source = {vmid=>123, drive=>'scsi0', bitmap=>'bitmap'};
my $dest = {vmid=>124, volid=>'local-lvm:vm-124-disk-0', 'zero-initialized'=>1};
my $jobs = {}; my $options = {'guest-agent'=>1, bwlimit=>17};
for my $case (['microvm',0,'drive'], ['pc-i440fx-9.2+pve0',1,'drive'],
              ['pc-q35-10.0+pve0',1,'block'], ['virt-10.0',1,'block']) {
    $PVE::QemuServer::Machine::machine = $case->[0];
    $PVE::QemuServer::Machine::calls = 0;
    @PVE::QemuServer::BlockJob::drive_args=(); @PVE::QemuServer::BlockJob::block_args=();
    PVE::QemuServer::BlockJob::mirror($source,$dest,$jobs,'complete',$options);
    Test::More::is($PVE::QemuServer::Machine::calls,$case->[1],"$case->[0] version parser calls");
    if ($case->[2] eq 'drive') {
        Test::More::is_deeply(\\@PVE::QemuServer::BlockJob::drive_args,
            [123,'drive-scsi0','local-lvm:vm-124-disk-0',124,1,$jobs,'complete',1,17,'bitmap'],
            "$case->[0] preserves drive mirror arguments");
    } else {
        Test::More::is_deeply(\\@PVE::QemuServer::BlockJob::block_args,
            [$source,$dest,$jobs,'complete',$options], "$case->[0] retains blockdev mirror");
    }
}
for my $bad ('microvm-invalid','unversioned') {
    $PVE::QemuServer::Machine::machine=$bad;
    eval { PVE::QemuServer::BlockJob::mirror($source,$dest,$jobs,'complete',$options); };
    Test::More::like($@,qr/unable to parse machine version/,"$bad still fails version validation");
}
Test::More::done_testing();
'''
    subprocess.run(['perl', '-e', perl, str(path)], check=True)

# QemuServer schema insertion is conditional for minimal fixtures, and is
# normalized to one entry immediately before balloon for real PVE layouts.
qs_code = patcher.split("<< 'PATCHQS'\n", 1)[1].split('\nPATCHQS', 1)[0]
with tempfile.TemporaryDirectory() as tmp:
    path = Path(tmp) / 'QemuServer.pm'
    transform = re.sub(r'^path = .*$', f'path = {str(path)!r}', qs_code, flags=re.M)
    schema_block = '''    # pve-microvm: register virtio-mem schema
    'virtio-mem' => {
        optional => 1,
        type => 'integer',
        minimum => 0,
        description => "Amount of hot-pluggable virtio-mem RAM in MiB for microvm guests.",
    },
'''
    minimal = 'use PVE::QemuServer::Machine;\nsub config_to_command {\n}\n'
    path.write_text(minimal)
    result = subprocess.run(['python3', '-c', transform], capture_output=True, text=True)
    assert result.returncode == 0 and schema_block not in path.read_text()
    full = '''use PVE::QemuServer::Machine;
our $confdesc = {
    balloon => {
        optional => 1,
        type => 'integer',
    },
};
sub config_to_command {
}
1;
'''
    def apply_qs(text):
        path.write_text(text)
        result = subprocess.run(['python3', '-c', transform], capture_output=True, text=True)
        return result, path.read_text()
    result, patched = apply_qs(full)
    assert result.returncode == 0
    assert patched.count(schema_block) == 1
    assert patched.index(schema_block) < patched.index('    balloon => {')
    result, twice = apply_qs(patched)
    assert result.returncode == 0 and twice == patched
    duplicated = full.replace('    balloon => {', schema_block + schema_block + '    balloon => {')
    result, normalized = apply_qs(duplicated)
    assert result.returncode == 0 and normalized == patched
    perl = r'''
use strict; use warnings; no warnings 'once';
BEGIN {
    package PVE::QemuServer::Machine;
    sub import { }
    $INC{'PVE/QemuServer/Machine.pm'} = 1;
    package PVE::QemuServer::MicroVM;
    sub import { }
    $INC{'PVE/QemuServer/MicroVM.pm'} = 1;
}
require $ARGV[0];
sub check_type {
    my ($schema, $key, $value) = @_;
    my $desc = $schema->{$key} or die "unknown setting '$key'\n";
    die "bad type\n" if $desc->{type} ne 'integer' || $value !~ /^\d+$/;
    die "below minimum\n" if $value < $desc->{minimum};
    return $value;
}
die 'virtio-mem rejected' unless check_type($main::confdesc, 'virtio-mem', 1024) == 1024;
'''
    subprocess.run(['perl', '-e', perl, str(path)], check=True)

triggers = (ROOT / 'debian/pve-microvm.triggers').read_text()
assert '/usr/share/perl5/PVE/QemuServer/BlockJob.pm' in triggers
assert '/usr/share/pve-manager/index.html.tpl' in triggers
print('BlockJob layout refusal, dry-run, idempotency and mirror dispatch passed')

# Execute apply/reapply/rollback against an isolated filesystem. Exercise both
# pristine installs and upgrades where Machine/QS are already stamped.
with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    upstream = root / 'usr/share/perl5/PVE/QemuServer'
    upstream.mkdir(parents=True)
    source = root / 'usr/share/pve-microvm'
    (source / 'ui').mkdir(parents=True)
    manager = root / 'usr/share/pve-manager'
    (manager / 'css').mkdir(parents=True)
    (manager / 'js').mkdir()
    (manager / 'index.html.tpl').write_text('<html>\n<head>\n</head>\n</html>\n')
    (source / 'MicroVM.pm').write_text('# deployed module\n')
    for asset in ('pve-microvm.js', 'pve-microvm.css'):
        (source / 'ui' / asset).write_text('fixture\n')
    machine = ("my $pattern = qr/(virt(?:-\\d+(\\.\\d+)+)?(\\+pve\\d+)?)/;\n"
               "sub machine_base_type {\n    return 'virt' if $machine_type =~ m/^virt/;\n}\n"
               "my $flags = {\n    virt => {},\n};\n"
               "sub get_vm_machine {\n    if ($machine !~ m/\\+pve\\d+?(?:\\.pxe)?$/) {\n    }\n}\n")
    qs = 'use PVE::QemuServer::Machine;\nsub config_to_command {\n}\n'
    machine_path = upstream / 'Machine.pm'
    qs_path = upstream.parent / 'QemuServer.pm'
    block_path = upstream / 'BlockJob.pm'
    blockdev_path = upstream / 'Blockdev.pm'
    blockdev_original = (ROOT / 'tests/fixtures/Blockdev.pm').read_text()
    hook = root / 'patch'
    hook.write_text(patcher.replace('/usr/share/', str(root / 'usr/share') + '/'))
    expected_modes = {
        machine_path: 0o640,
        qs_path: 0o600,
        block_path: 0o644,
        blockdev_path: 0o660,
    }
    index_path = manager / 'index.html.tpl'
    for kind in ('fresh', 'legacy'):
        machine_path.write_text(machine)
        qs_path.write_text(qs)
        block_path.write_text(original)
        blockdev_path.write_text(blockdev_original)
        for target, mode in expected_modes.items():
            target.chmod(mode)
        index_path.chmod(0o640)
        (source / '.applied').unlink(missing_ok=True)
        backup = source / 'backup'
        if backup.exists():
            import shutil
            shutil.rmtree(backup)
        if kind == 'fresh':
            blockdev_path.write_text('unsupported upstream layout\n')
            result = subprocess.run(['bash', str(hook), 'apply'], capture_output=True)
            assert result.returncode != 0
            assert machine_path.read_text() == machine and qs_path.read_text() == qs
            assert block_path.read_text() == original
            assert not backup.exists()
            blockdev_path.write_text(blockdev_original)
        if kind == 'legacy':
            # Match a 0.3.28 stamped installation, without creating a modern
            # manifest that would bless its historical backups.
            functions = hook.read_text().split('cmd_apply() {')[0]
            subprocess.run(['bash', '-c', functions + '\npatch_machine\npatch_qemu_server'],
                           check=True, capture_output=True)
            (source / '.applied').write_text('legacy')
            backup.mkdir()
            (backup / 'Machine.pm.orig').write_text('stale')
            (backup / 'QemuServer.pm.orig').write_text('stale')
        subprocess.run(['bash', str(hook), 'apply'], check=True, capture_output=True)
        for target, mode in expected_modes.items():
            assert (target.stat().st_mode & 0o7777) == mode, f'mode changed for {target}'
        assert (index_path.stat().st_mode & 0o7777) == 0o640
        assert "pve-microvm: unversioned microvm uses -drive" in block_path.read_text()
        assert (backup / 'BlockJob.pm.orig').read_text() == original
        subprocess.run(['sha256sum', '-c', str(backup / 'blockjob.sha256')], check=True,
                       capture_output=True)
        once = [p.read_text() for p in (machine_path, qs_path, block_path, blockdev_path)]
        manifest = (backup / 'blockjob.sha256').read_text()
        # A comment is not a script include, and missing </head> fails closed.
        comment_only = '<html>\n<!-- <script src="/pve2/js/pve-microvm.js"></script> -->\n</html>\n'
        index_path.write_text(comment_only)
        result = subprocess.run(['bash', str(hook), 'apply'], capture_output=True)
        assert result.returncode != 0 and index_path.read_text() == comment_only
        assert b'no </head> insertion anchor' in result.stderr
        assert not list(manager.glob('.index.html.tpl.*'))
        # Missing deployed assets also make status truthful.
        (manager / 'css/pve-microvm.css').unlink()
        status = subprocess.run(['bash', str(hook), 'status'], check=True,
                                capture_output=True, text=True)
        assert status.stdout.strip() == 'not applied'
        # Replacing the manager template must make status fail closed until the
        # same stamped apply path atomically injects the script again.
        index_path.write_text('<html>\n<head>\n</head>\n</html>\n')
        index_path.chmod(0o604)
        status = subprocess.run(['bash', str(hook), 'status'], check=True,
                                capture_output=True, text=True)
        assert status.stdout.strip() == 'not applied'
        subprocess.run(['bash', str(hook), 'apply'], check=True, capture_output=True)
        assert re.search(
            r'(?m)^[ \t]*<script\b[^>]*\bsrc="/pve2/js/pve-microvm\.js"[^>]*></script>[ \t]*$',
            index_path.read_text(),
        )
        assert (index_path.stat().st_mode & 0o7777) == 0o604
        inline = ('<html><head><meta charset="utf-8">'
                  '<script type="text/javascript" src="/pve2/js/pve-microvm.js"></script>'
                  '</head></html>\n')
        index_path.write_text(inline)
        subprocess.run(['bash', str(hook), 'apply'], check=True, capture_output=True)
        assert index_path.read_text() == inline
        assert (manager / 'css/pve-microvm.css').is_file()
        status = subprocess.run(['bash', str(hook), 'status'], check=True,
                                capture_output=True, text=True)
        assert status.stdout.startswith('applied (')
        assert once == [p.read_text() for p in (machine_path, qs_path, block_path, blockdev_path)]
        assert manifest == (backup / 'blockjob.sha256').read_text()
        # Concurrent stamped refreshes serialize through the patch lock.
        first = subprocess.Popen(['bash', str(hook), 'apply'], stdout=subprocess.PIPE,
                                 stderr=subprocess.PIPE)
        second = subprocess.Popen(['bash', str(hook), 'apply'], stdout=subprocess.PIPE,
                                  stderr=subprocess.PIPE)
        first_out = first.communicate(timeout=120)
        second_out = second.communicate(timeout=120)
        assert first.returncode == 0 and second.returncode == 0, (first_out, second_out)
        # File-trigger replacement of just BlockJob must leave the stamped
        # fast path and reapply safely, pairing the new pristine original.
        replacement = original.replace('use warnings;', 'use warnings;\n# upstream update')
        block_path.write_text(replacement)
        subprocess.run(['bash', str(hook), 'apply'], check=True, capture_output=True)
        assert (backup / 'BlockJob.pm.orig').read_text() == replacement
        assert 'upstream update' in block_path.read_text()
        # Old stamped installs need the new mapping even when earlier hooks exist.
        blockdev_path.write_text(blockdev_original)
        (backup / 'Blockdev.pm.orig').unlink()
        (backup / 'blockdev.sha256').unlink()
        subprocess.run(['bash', str(hook), 'apply'], check=True, capture_output=True)
        assert 'pve-microvm: resolve anonymous virtio disks' in blockdev_path.read_text()
        assert (backup / 'Blockdev.pm.orig').read_text() == blockdev_original
        # Trigger replacing Blockdev must capture the new pristine original.
        blockdev_replacement = blockdev_original.replace('use warnings;', 'use warnings;\n# upstream update')
        blockdev_path.write_text(blockdev_replacement)
        subprocess.run(['bash', str(hook), 'apply'], check=True, capture_output=True)
        assert (backup / 'Blockdev.pm.orig').read_text() == blockdev_replacement
        subprocess.run(['sha256sum', '-c', str(backup / 'blockdev.sha256')], check=True,
                       capture_output=True)
        if kind == 'legacy':
            assert not (backup / 'patched.sha256').exists()
            prior = machine_path.read_text()
            result = subprocess.run(['bash', str(hook), 'revert'], capture_output=True)
            assert result.returncode != 0 and machine_path.read_text() == prior
        else:
            # A changed backup/live file must refuse restoration before any
            # upstream files or deployed module are removed.
            block_path.write_text(block_path.read_text() + '# admin change\n')
            prior = machine_path.read_text()
            result = subprocess.run(['bash', str(hook), 'revert'], capture_output=True)
            assert result.returncode != 0 and machine_path.read_text() == prior
            block_path.write_text(block_path.read_text().removesuffix('# admin change\n'))
            subprocess.run(['bash', str(hook), 'revert'], check=True, capture_output=True)
            assert block_path.read_text() == replacement
            assert blockdev_path.read_text() == blockdev_replacement
            assert machine_path.read_text() == machine and qs_path.read_text() == qs
print('BlockJob fresh/legacy upgrade, stamped apply, replacement and verified rollback passed')

# The shared copy primitive cleans its sibling temp after a replace failure.
atomic = re.search(r'atomic_copy_file\(\) \{.*?\n\}', patcher, re.S).group()
atomic_helper = patcher.split("PVE_MICROVM_ATOMIC_HELPER=\"$(cat <<'PVEATOMICPY'\n", 1)[1].split(
    '\nPVEATOMICPY\n)"', 1
)[0]
with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    src = root / 'source'
    src.write_text('fixture\n')
    dst = root / 'destination'
    dst.mkdir()
    result = subprocess.run(['bash', '-c', atomic + f'\natomic_copy_file {src} {dst}'],
                            capture_output=True,
                            env={**os.environ, 'PVE_MICROVM_ATOMIC_HELPER': atomic_helper})
    assert result.returncode != 0
    assert not list(root.glob('.destination.*'))
with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    source = root / 'source'
    source.write_text('replacement\n')
    target = root / 'target'
    target.write_text('original\n')
    link = root / 'link'
    link.symlink_to(target)
    atomic_exec = atomic_helper + '''\nimport sys\natomic_write(sys.argv[1], b"replacement\\n")\n'''
    subprocess.run(['python3', '-c', atomic_exec, str(link)], check=True)
    assert not link.is_symlink() and (link.stat().st_mode & 0o7777) == 0o644
assert 'install -m 644' not in patcher
assert 'cp -a ' not in patcher
print('Atomic copy cleanup, symlink replacement mode and live-copy primitive contracts passed')
