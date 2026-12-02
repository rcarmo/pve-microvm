#!/bin/bash
# Pre-release CPU/allocation captures are deleted immediately after analysis.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck disable=SC1091
source "$ROOT/tools/pve-microvm-env.sh"
pve_microvm_env tests
command -v valgrind >/dev/null || { echo 'Install valgrind before running profiled tests' >&2; exit 1; }
RUN_ID=$(date -u +%Y%m%dT%H%M%SZ)-$$
REPORT="$PVE_MICROVM_RUN_DIR/profiles/$RUN_ID"
mkdir -p "$REPORT"
trap 'rm -rf "$REPORT"' EXIT
# Valgrind passes its tool name as argv[0] to traced executables. uutils
# coreutils rejects that name because these binaries are multicall symlinks.
DATE_TARGET=$(readlink -f /usr/bin/date)
CAT_TARGET=$(readlink -f /usr/bin/cat)
if [[ "$DATE_TARGET" == *uutils* || "$DATE_TARGET" == *cargo/bin/coreutils* || \
      "$CAT_TARGET" == *uutils* || "$CAT_TARGET" == *cargo/bin/coreutils* ]]; then
    [ -x /usr/bin/gnudate ] || {
        echo 'Install gnu-coreutils before running Valgrind child tracing on uutils hosts' >&2
        exit 1
    }
    mkdir -p "$REPORT/gnu-bin"
    while IFS= read -r gnu_tool; do
        case "$gnu_tool" in
            /usr/bin/gnu*)
                [ -x "$gnu_tool" ] || continue
                ln -sf "$gnu_tool" "$REPORT/gnu-bin/${gnu_tool#/usr/bin/gnu}"
                ;;
        esac
    done < <(dpkg -L gnu-coreutils)
    export PATH="$REPORT/gnu-bin:$PATH"
    hash -r
fi
if [[ "${1-}" == "--check-child-tracing" ]]; then
    valgrind --tool=memcheck --trace-children=yes --error-exitcode=99 \
        bash -c 'date +%s >/dev/null && mktemp -u >/dev/null'
    exit $?
fi
workload=(bash "$ROOT/tests/run-tests.sh")
workload_label='full local regression suite'
if [[ ${1-} == -- && $# -gt 1 ]]; then
    shift
    workload=("$@")
    workload_label='explicit pre-release workload'
elif [[ $# -ne 0 ]]; then
    printf 'Usage: %s [-- command [args...]]\n' "$0" >&2
    exit 2
fi
source_revision=$(git -C "$ROOT" rev-parse HEAD)
SUMMARY="$ROOT/docs/profiling/latest.md"
mkdir -p "$(dirname "$SUMMARY")"
{
    printf '%s\n' "$source_revision"
    git -C "$ROOT" status --short
    valgrind --version
    bash --version | sed -n '1p'
    python3 --version
    printf 'Commands: Callgrind CPU pass; Memcheck allocation pass; both trace children\n'
    printf 'CPU: instrumented instruction events (not wall-clock samples); allocations: full xtree events\n'
    printf 'Valgrind tools cannot run together: equivalent workload captured twice as a pair\n'
    printf 'Workload: %s; TMPDIR=%s\n' "$workload_label" "$TMPDIR"
} > "$REPORT/receipt.txt"
set +e
PVE_MICROVM_UNDER_VALGRIND=1 valgrind --tool=callgrind --trace-children=yes \
    --callgrind-out-file="$REPORT/cpu.%p" --log-file="$REPORT/callgrind.%p.log" \
    "${workload[@]}" > "$REPORT/cpu-tests.log" 2>&1
cpu_rc=$?
PVE_MICROVM_UNDER_VALGRIND=1 valgrind --tool=memcheck --trace-children=yes --xtree-memory=full \
    --xtree-memory-file="$REPORT/heap.%p" --log-file="$REPORT/memcheck.%p.log" \
    "${workload[@]}" > "$REPORT/tests.log" 2>&1
heap_rc=$?
rc=$((cpu_rc || heap_rc))
set -e
printf 'CPU pass: %s; heap pass: %s\n' "$cpu_rc" "$heap_rc" >> "$REPORT/receipt.txt"
printf 'Temporary profiling capture: %s\n' "$REPORT"
tail -8 "$REPORT/tests.log"
# Analyse the largest processes before deleting all raw captures. Whole-tree
# annotation takes longer than tests and adds no value for tiny helper processes.
python3 "$ROOT/scripts/analyse-profiles.py" "$REPORT" > "$REPORT/profile-summary.log"
{
    printf '# Latest pre-release profiling\n\n'
    printf 'Workload: %s, run once for each profile type.\n\n' "$workload_label"
    printf 'Exit codes: CPU run %s; allocation run %s (zero means success).\n\n' "$cpu_rc" "$heap_rc"
    printf 'Source revision: `%s`.\n\n' "$source_revision"
    printf 'Tool version: `%s`.\n\n' "$(valgrind --version)"
    cat "$REPORT/profile-summary.md"
    printf '\n## Analysis\n\n'
    printf 'Review the measured hotspots against the selected workload. Raw profiles and\n'
    printf 'temporary files are deleted after analysis.\n'
} > "$SUMMARY"
exit "$rc"
