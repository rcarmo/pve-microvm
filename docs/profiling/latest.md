# Latest pre-release profiling

Workload: `tests/test-guest-agent.py` and `tests/test-vm-safety.py`, run with
`python3 -S` once per profile type. The full 107-check suite ran separately
without instrumentation.

Exit codes: CPU run 0; allocation run 0 (zero means success).

Source revision: `9b18dbcf1223dd904880df1afa4504c64ca281c2`.

Tool version: `valgrind-3.26.0`.

CPU profiles: 703; allocation profiles: 703.

Callgrind counts executed instructions. Memcheck counts cumulative allocated bytes and objects. The two runs use the same test workload. These counts do not measure elapsed time.

## Highest instruction counts

* 909862259: `python3 tests/test-vm-safety.py`
* 866888827: `python3 tests/test-guest-agent.py`
* 24761793: `bash`
* 24761668: `bash`
* 24711657: `bash`
* 24680278: `bash`

## Largest allocations

* 149498211 / 39246: `python3 tests/test-vm-safety.py`
* 128286538 / 37732: `python3 tests/test-guest-agent.py`
* 7011588 / 5756: `sh`
* 1308075 / 28579: `bash`
* 1271088 / 30049: `bash`
* 1269782 / 30350: `bash`

## Analysis

The two Python test drivers dominate the measured CPU and allocations. The
largest traced Bash process used about 25 million instructions; the largest
traced child allocation total was about 7 MB. These are mock-test costs, not
measurements of Proxmox or guest runtime. The focused run avoids profiling
unchanged lint and package-compression tools. No further product hotspot was
identified in this workload. Raw captures were deleted.
