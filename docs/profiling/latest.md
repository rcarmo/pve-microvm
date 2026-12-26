# v0.4.8 command validation

Callgrind and Memcheck (Valgrind 3.22.0) each exercised 600 calls to the Perl
command validator: 200 each with the packaged kernel and explicit initrd, an
explicit reset override, and a custom kernel. Each call checked the resulting
kernel command line. Both passes succeeded before and after tuning.

| Equivalent workload | Instructions | Allocated bytes | Allocations |
|---|---:|---:|---:|
| Initial fix | 151,881,779 | 11,945,123 | 46,848 |
| Release candidate | 148,044,202 | 11,944,995 | 46,545 |

Stopping at the first valid kernel token and avoiding an unconditional split
of each Linux command line saved 3.84 million instructions (2.5%) and 303
allocations (0.65%). Allocated bytes were effectively unchanged. The counts
include Perl startup and argument tokenisation, not VM boot time or apt I/O.
Raw captures were removed after comparison.
