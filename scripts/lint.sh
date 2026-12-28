#!/bin/bash
# Fast, host-independent checks. No Proxmox services or files are changed.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

shell_files=(tools/*.sh tools/lib/*.sh kernel/*.sh scripts/*.sh tests/*.sh
    debian/pve-microvm.postinst debian/pve-microvm.prerm)
# Discover extensionless shell entry points, such as microvm-guest-agent.
for script in tools/*; do
    [[ -f $script && $script != *.sh ]] || continue
    IFS= read -r first < "$script" || continue
    case "$first" in
        '#!/bin/sh'|'#!/bin/bash'|'#!/usr/bin/env bash') shell_files+=("$script") ;;
    esac
done
printf '%s\n' 'ShellCheck and shell syntax'
shellcheck -S warning "${shell_files[@]}"
for script in "${shell_files[@]}"; do
    IFS= read -r first < "$script"
    case "$first" in
        '#!/bin/sh') sh -n "$script" ;;
        *) bash -n "$script" ;;
    esac
done

printf '%s\n' 'JavaScript syntax'
for script in ui/*.js; do
    node --check "$script"
done

printf '%s\n' 'Python syntax (including embedded patcher code)'
python3 -S -W error - tests/*.py scripts/*.py <<'PY'
import re
import sys
from pathlib import Path

for name in sys.argv[1:]:
    compile(Path(name).read_bytes(), name, 'exec')

path = Path('tools/pve-microvm-patch')
patcher = path.read_text()
starts = list(re.finditer(
    r"^[ \t]*(?:python3\b[^<\n]*|PVE_MICROVM_ATOMIC_HELPER=\"\$\(cat )"
    r"<<[ \t]*'([A-Z][A-Z_0-9]*)'\n", patcher, re.MULTILINE,
))
if not starts:
    raise SystemExit(f'{path}: no embedded Python blocks found')
for start in starts:
    delimiter = start[1]
    body, end, _ = patcher[start.end():].partition(f'\n{delimiter}\n')
    if not end:
        raise SystemExit(f'{path}: missing end marker for {delimiter}')
    # Keep syntax error line numbers aligned with the shell source.
    prefix = '\n' * patcher.count('\n', 0, start.end())
    compile(prefix + body + '\n', str(path), 'exec')
PY
