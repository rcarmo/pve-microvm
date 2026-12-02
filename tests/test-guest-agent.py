#!/usr/bin/env python3
"""Run the shipped POSIX launcher with fixture device paths and a stub agent."""
import subprocess
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
source = (root / 'tools/microvm-guest-agent').read_text()
identity = 'org.qemu.guest_agent.0'
with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp)
    dev = work / 'dev'
    ports = work / 'sys/class/virtio-ports'
    links = dev / 'virtio-ports'
    links.mkdir(parents=True)
    ports.mkdir(parents=True)
    waits = work / 'waits'
    launcher = (source.replace('/usr/', f'{work}/usr/')
                .replace('/sys/', f'{work}/sys/').replace('/dev/', f'{work}/dev/')
                .replace('sleep 1', f'echo tick >> "{waits}"'))
    for subdir in ('sbin', 'bin'):
        agent = work / f'usr/{subdir}/qemu-ga'
        agent.parent.mkdir(parents=True)
        agent.write_text('#!/bin/sh\nprintf "%s\\n" "$0" "$@"\n')
        agent.chmod(0o755)

    def run():
        waits.unlink(missing_ok=True)
        return subprocess.run(['sh', '-c', launcher], text=True, capture_output=True, timeout=30)

    def expect(path, subdir='sbin'):
        result = run()
        assert not waits.exists(), result.stderr
        assert result.returncode == 0 and result.stdout.splitlines() == [
            str(work / f'usr/{subdir}/qemu-ga'), '--method=virtio-serial', f'--path={path}',
        ], result

    def port(numeric, name, character=True):
        (ports / numeric).mkdir()
        (ports / numeric / 'name').write_text(name + '\n')
        device = dev / numeric
        if character:
            device.symlink_to('/dev/null')
        else:
            device.touch()
        return device

    port('vport1p1', 'unrelated.virtio.port')
    for number in ('vport2p1', 'vport4p1', 'vport7p1'):
        device = port(number, identity)
        named = links / identity
        named.symlink_to(device)
        expect(named)
        named.unlink()
        expect(device)
        device.unlink()
    port('vport3p1', identity, character=False)
    result = run()
    assert result.returncode == 1 and 'timed out waiting' in result.stderr and not result.stdout, result
    assert waits.read_text().splitlines() == ['tick'] * 60
    (work / 'usr/sbin/qemu-ga').unlink()
    expect(port('vport9p1', identity), 'bin')

print('Guest agent: named link, shifted virtio ports, bounded wait, and both qemu-ga install paths verified')
