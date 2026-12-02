# Latest pre-release profiling

Workload: full local regression suite, run once for each profile type.

Exit codes: CPU run 0; allocation run 0 (zero means success).

Source revision: `d43b6953b75b8beb7c04589c2cbd957aaa331566`.

Tool version: `valgrind-3.26.0`.

CPU profiles: 3509; allocation profiles: 3499.

Callgrind counts executed instructions. Memcheck counts cumulative allocated bytes and objects. The two runs use the same test workload. These counts do not measure elapsed time.

## Highest instruction counts

* 32789756822: `shellcheck tests/boot-landlock.sh`
* 1880394903: `python3 tests/test-build-and-docs.py`
* 1215040652: `python3 tests/test-audit-regressions.py`
* 1001680488: `python3 tests/test-tools-and-ui.py`
* 909212489: `python3 tests/test-blockdev-patch.py`
* 906245407: `python3 tests/test-blockjob-patch.py`

## Largest allocations

* 756779057 / 326: `dpkg-deb`
* 756778983 / 326: `dpkg-deb`
* 311108013 / 478747: `python3 tests/test-build-and-docs.py`
* 187161597 / 51694: `python3 tests/test-audit-regressions.py`
* 168409462 / 39762: `python3 tests/test-blockjob-patch.py`
* 157913776 / 42817: `python3 tests/test-tools-and-ui.py`

## Analysis

Python startup and imports use most of the measured work in the mock tests.
The tests do not measure PVE runtime or guest performance. Each test keeps its
process isolation. Raw profiles and temporary files are deleted after analysis.

Both passes completed all 106 checks on the `v0.4.5` tree. Test-only static
analysis (`shellcheck`) and archive compression (`dpkg-deb`) account for the
largest single-process instruction and allocation totals. Three runtime
repeated-work hotspots found during pre-release profiling were fixed and
remeasured:

- `tools/pve-microvm-patch` replaced `import tempfile`/`import re` and repeated
  per-file copy subprocesses with built-in `os`/`stat` `O_EXCL|O_NOFOLLOW`
  writes and batched backup, UI and rollback passes. On the equivalent
  `apply + stamped-apply + status + revert` fixture workload, instructions fell
  from 2,547,353,828 to 851,103,400 (−66.6%), allocated bytes from 331,053,859
  to 82,747,354 (−75.0%), allocated objects from 217,068 to 140,820 (−35.1%),
  and traced processes from 92 to 79.
- `tools/pve-microvm-share` and `tools/pve-microvm-ssh-agent` replaced Python
  subprocesses for `/proc/<pid>/stat` start-time reads with Bash builtins.
- `tools/pve-microvm-run` added `python3 -S` to its `qm guest exec` JSON parser,
  reducing `tests/test-tools-and-ui.py` cumulative allocations from 206,451,817
  bytes (58,613 objects) to 157,913,776 bytes (42,817 objects; −23.5% bytes,
  −27.0% objects).
