# v0.4.7 pre-release profiling

Source: PR #29 at `7925117e314592ad4dfc6c87e541d650b2e34a88`, merged as
`30d8c7205a91a1719115af697177985a5bf6425d`. The shipped verifier is unchanged
between these revisions.

The full local regression suite ran separately without instrumentation:
**107 passed, 0 failed**. Both actual import callers also passed supplementary
activation and cleanup fault tests.

## Focused paired captures

The actual Perl verifier was extracted without modification and invoked against
an isolated storage mock. Ten scenarios covered inactive and already-active
qcow2, raw LVM, directory storage, empty size, metadata errors, activation failure
before and after device creation, deactivation failure, and combined errors.
The same 21 assertions passed in separate Callgrind and Memcheck runs.

Tool: `valgrind-3.22.0`, Perl 5.38 on Linux x86-64.

| Measurement | Result |
|---|---:|
| CPU pass exit code | 0 |
| Allocation pass exit code | 0 |
| Executed instructions | 171,674,069 |
| Cumulative allocated bytes | 15,707,374 |
| Cumulative allocation objects | 75,071 |
| Bytes still allocated at exit | 7,203,930 |

Instruction counts are instrumentation events, not latency samples. The retained
Perl allocations at exit are not proof of a product leak. This workload includes
interpreter startup and Test::More and does not measure LVM command execution on
Proxmox.

## Hotspot review and limits

CPU annotation attributes about 94.5% of instructions to `perl_parse`, including
module compilation; the largest named parser entry is `Perl_yylex`. This is
startup/test-module cost. The verifier uses one configuration load, checks
ownership before activation, and performs one size lookup and at most one
activation/deactivation pair. No repeated product operation requiring a tuning
change was identified. No product performance improvement is claimed.

Allocation annotation could not resolve individual Perl allocation function
names with this toolchain. Cumulative byte/object totals were present and
reviewed, but allocation hotspots cannot be attributed to a particular product
function from this capture.

Two broader child-tracing attempts were interrupted during the CPU pass. They
produced no completed CPU/allocation pair and are excluded from passing
evidence. The focused paired run above completed. Raw profiles, annotations,
mock fixtures and disposable logs were deleted after analysis.
