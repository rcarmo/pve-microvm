"""Exercise the guest finaliser without chroot or host policy changes."""
import os
from pathlib import Path
import subprocess
import tempfile

script = Path('tools/lib/finish-debian-policy.sh').read_text()
stub = '''#!/bin/sh

# For most Docker users, "apt-get install" only happens during "docker build",
# where starting services doesn't work and often fails in humorous ways. This
# prevents those failures by stopping the services from attempting to start.

exit 101
'''
with tempfile.TemporaryDirectory() as d:
    root = Path(d)
    policy = root / 'policy-rc.d'
    for name, body in [('dpkg-query', 'exit "$QUERY"'), ('dpkg-divert', 'echo "$DIVERT"')]:
        tool = root / name
        tool.write_text('#!/bin/sh\n' + body + '\n')
        tool.chmod(0o755)
    def finish(query=1, divert=''):
        return subprocess.run(['sh', '-s'], input=script.replace('policy=/usr/sbin/policy-rc.d',
                              'policy="$TEST_POLICY"'), text=True,
                              env=dict(os.environ, PATH=d+':'+os.environ['PATH'], TEST_POLICY=str(policy),
                                       QUERY=str(query), DIVERT=divert)).returncode
    assert finish() == 0
    for body, owner, divert, rc in [(stub, 0, '', 0), (stub, 2, '', 2), (stub, 1, 'local diversion', 0),
                                    (stub+'# admin\n', 1, '', 0), ('#!/bin/sh\nexit 101\n', 1, '', 0)]:
        policy.write_text(body)
        assert finish(owner, divert) == rc and policy.read_text() == body
    target = root / 'managed'
    target.write_text(stub)
    policy.unlink()
    policy.symlink_to(target)
    assert finish() == 0 and policy.is_symlink() and target.read_text() == stub
    policy.unlink()
    policy.write_text(stub)
    assert finish() == 0 and not policy.exists()
print('Debian guest service policy cases passed')
