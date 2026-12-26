#!/bin/sh
# Run inside the trusted rootfs, after the last package transaction.
set -eu
policy=/usr/sbin/policy-rc.d
[ -f "$policy" ] && [ ! -L "$policy" ] || exit 0
# Exact debuerreotype stub, not merely a script containing 'exit 101'.
cmp -s "$policy" - <<'DOCKER_POLICY' || exit 0
#!/bin/sh

# For most Docker users, "apt-get install" only happens during "docker build",
# where starting services doesn't work and often fails in humorous ways. This
# prevents those failures by stopping the services from attempting to start.

exit 101
DOCKER_POLICY
if dpkg-query -S "$policy" >/dev/null 2>&1; then exit 0; else status=$?; fi
[ "$status" = 1 ] || exit "$status"
diversion=$(dpkg-divert --list "$policy")
[ -z "$diversion" ] || exit 0
rm -- "$policy"
