# Latest pre-release profiling

Workload: compile the Python files and embedded patcher bodies, then apply,
reapply and repair the QemuServer patch fixture. The full lint and regression
gate ran separately.

Exit codes: CPU run 0; allocation run 0 (zero means success).

Source revision: `d2b8227c3a2467a060a2229211334bb6709a8a0a`.

Tool version: `valgrind-3.26.0`.

CPU profiles: 23; allocation profiles: 23.

Callgrind counts executed instructions. Memcheck counts cumulative allocated bytes and objects. The two runs use the same test workload. These counts do not measure elapsed time.

## Highest instruction counts

* 627577984: Python syntax compiler
* 484786725: `python3`
* 484769454: `python3`
* 484747753: `python3`
* 11308692: `perl`
* 3232497: `bash`

## Largest allocations

* 90316209 / 27992: Python syntax compiler
* 68607229 / 21878: `python3`
* 68606063 / 21877: `python3`
* 68606033 / 21876: `python3`
* 962675 / 5951: `perl`
* 356972 / 408: `grep`

## Analysis

The Python subprocesses dominated both profiles. Switching to `python3 -S`
removed unnecessary site initialisation and reduced the equivalent bulk
syntax check and each patch invocation by less than 1% in CPU instructions
and allocated bytes. The compile/reapply checks passed in both passes. This
workload does not measure guest performance. Raw captures were deleted.
