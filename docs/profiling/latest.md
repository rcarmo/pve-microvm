# Latest pre-release profiling

Workload: full local regression suite, run once for each profile type.

Exit codes: CPU run 0; allocation run 0 (zero means success).

Release source revision: `85560c57ffe3aa1e2259335a94e7ecb0cfa3d7a0` (same tree as measured before the commit email rewrite).

Tool version: `valgrind-3.26.0`.

CPU profiles: 2116; allocation profiles: 2116.

Callgrind counts executed instructions. Memcheck counts cumulative allocated bytes and objects. The two runs use the same test workload. These counts do not measure elapsed time.

## Highest instruction counts

* 909797435: `python3 tests/test-blockdev-patch.py`
* 896131968: `python3 tests/test-audit-regressions.py`
* 894558410: `python3 tests/test-vm-safety.py`
* 888768054: `python3 tests/test-template-storage.py`
* 887039646: `python3 tests/test-blockjob-patch.py`
* 872883219: `python3 tests/test-postinst.py`

## Largest allocations

* 153980545 / 39009: `python3 tests/test-blockjob-patch.py`
* 141494041 / 38608: `python3 tests/test-vm-safety.py`
* 140056752 / 43187: `python3 tests/test-audit-regressions.py`
* 138413142 / 39712: `python3 tests/test-blockdev-patch.py`
* 137239861 / 38451: `python3 tests/test-template-storage.py`
* 128849324 / 37764: `python3 tests/test-postinst.py`

## Analysis

Python startup and imports use most of the measured work in the mock tests.
The tests do not measure PVE runtime or guest performance. Each test keeps its
process isolation. Raw profiles and temporary files are deleted after analysis.

Both passes completed all 101 checks, including the QEMU resize test. The VM
lifecycle regression driver used about 895 million instructions and allocated
141 million bytes across 38,608 objects; other isolated Python drivers used
similar resources. No material new runtime hotspot was identified by these
mock tests. Ubuntu 26.04 Valgrind needed the GNU coreutils for traced subprocesses;
the paired runs used a temporary GNU-only override for those tools.
