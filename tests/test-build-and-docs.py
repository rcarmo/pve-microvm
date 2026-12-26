#!/usr/bin/env python3
"""Regression checks for packaging, kernel-builder guards and public hygiene."""

from __future__ import annotations

import hashlib
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
PROJECT_ENV_KEYS = (
    "PROJECT_TMP_BASE",
    "PROJECT_TMP_ROOT",
    "PROJECT_ORIGINAL_TMPDIR",
    "PVE_MICROVM_TMP_ROOT",
    "PVE_MICROVM_RUN_DIR",
    "PVE_MICROVM_KERNEL_DIR",
    "PVE_MICROVM_BUILD_DIR",
    "PVE_MICROVM_CACHE_DIR",
    "PVE_MICROVM_TEST_DIR",
    "PVE_MICROVM_LOG_DIR",
    "MAKEFLAGS",
    "MFLAGS",
    "MAKELEVEL",
)


def clean_project_env(base_dir: Path | str, **updates: str) -> dict[str, str]:
    """Return an environment with no inherited project/make state."""
    env = os.environ.copy()
    for key in PROJECT_ENV_KEYS:
        env.pop(key, None)
    project_root = Path(base_dir).resolve()
    env["PROJECT_TMP_BASE"] = str(project_root.parent)
    env["PROJECT_TMP_ROOT"] = str(project_root)
    env.update(updates)
    return env


def run(
    *args: object,
    cwd: Path = ROOT,
    env: dict[str, str] | None = None,
    ok: bool = True,
) -> subprocess.CompletedProcess[str]:
    result = subprocess.run(
        [str(arg) for arg in args],
        cwd=cwd,
        env=env,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
    )
    if ok and result.returncode != 0:
        raise AssertionError(
            f"command failed ({result.returncode}): {' '.join(map(str, args))}\n{result.stdout}"
        )
    if not ok and result.returncode == 0:
        raise AssertionError(f"command unexpectedly succeeded: {' '.join(map(str, args))}\n{result.stdout}")
    return result


def tracked_files() -> list[Path]:
    output = run("git", "ls-files", "-z").stdout
    return [ROOT / entry for entry in output.split("\0") if entry]


def tree(path: Path) -> dict[str, tuple[int, str]]:
    files: dict[str, tuple[int, str]] = {}
    for item in sorted(path.rglob("*")):
        if item.is_file():
            relative = item.relative_to(path).as_posix()
            mode = stat.S_IMODE(item.stat().st_mode)
            files[relative] = (mode, hashlib.sha256(item.read_bytes()).hexdigest())
    return files


def copy_checkout(destination: Path) -> None:
    for source in tracked_files():
        if not source.exists():
            continue
        target = destination / source.relative_to(ROOT)
        target.parent.mkdir(parents=True, exist_ok=True)
        if source.is_symlink():
            target.symlink_to(os.readlink(source))
        else:
            shutil.copy2(source, target)


def archive_triggers(deb: Path) -> str:
    archive = subprocess.run(
        ["dpkg-deb", "--ctrl-tarfile", str(deb)],
        check=True,
        stdout=subprocess.PIPE,
    ).stdout
    result = subprocess.run(
        ["tar", "-xOf", "-", "./triggers"],
        input=archive,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        check=True,
    )
    return result.stdout.decode()


def build_deb(checkout: Path, env: dict[str, str], require_kernel: str) -> Path:
    build_env = env | {"REQUIRE_KERNEL": require_kernel}
    run("make", "deb", cwd=checkout, env=build_env)
    candidates = list((Path(env["PROJECT_TMP_ROOT"]) / "build" / "deb").rglob("pve-microvm_*.deb"))
    if not candidates:
        raise AssertionError("make deb produced no Debian archive")
    return max(candidates, key=lambda path: path.stat().st_mtime_ns)


def assert_mode(root: Path, relative: str, expected: int) -> None:
    actual = stat.S_IMODE((root / relative).stat().st_mode)
    if actual != expected:
        raise AssertionError(f"{relative}: expected mode {expected:04o}, got {actual:04o}")


def test_packaging_parity() -> None:
    with tempfile.TemporaryDirectory(prefix="pve-microvm-packaging-") as temporary:
        base = Path(temporary).resolve()
        checkout = base / "checkout"
        checkout.mkdir()
        copy_checkout(checkout)

        project_root = base / "scratch" / "pve-microvm"
        env = clean_project_env(project_root)
        kernel_dir = project_root / "build" / "kernel"
        kernel_dir.mkdir(parents=True)
        env["PVE_MICROVM_KERNEL_DIR"] = str(kernel_dir)

        no_kernel_deb = build_deb(checkout, env, "0")
        no_kernel_listing = run("dpkg-deb", "-c", no_kernel_deb).stdout
        for path in (
            "./usr/share/pve-microvm/vmlinuz",
            "./usr/share/pve-microvm/initrd",
            "./usr/share/pve-microvm/kernel/build.config",
        ):
            if path in no_kernel_listing:
                raise AssertionError(f"kernel-less package unexpectedly contains {path}")

        for name in ("vmlinuz-microvm", "initrd-microvm", "kernel-config"):
            (kernel_dir / name).write_text(f"fixture: {name}\n")

        with_kernel_deb = build_deb(checkout, env, "1")
        listing = run("dpkg-deb", "-c", with_kernel_deb).stdout
        expected_payload = (
            "./usr/share/pve-microvm/vmlinuz",
            "./usr/share/pve-microvm/initrd",
            "./usr/share/pve-microvm/kernel/build.config",
            "./usr/share/pve-microvm/ui/pve-microvm.js",
            "./usr/lib/systemd/system/pve-microvm-early.service",
            "./usr/share/pve-microvm/pve-microvm-patch",
        )
        missing = [path for path in expected_payload if path not in listing]
        if missing:
            raise AssertionError(f"package payload is incomplete: {missing}")

        control = run("dpkg-deb", "-I", with_kernel_deb).stdout
        if "Depends:" not in control or "python3" not in control:
            raise AssertionError("package control does not depend on python3")
        triggers = archive_triggers(with_kernel_deb)
        for watched in ("index.html.tpl", "Machine.pm", "QemuServer.pm", "BlockJob.pm", "Blockdev.pm"):
            if watched not in triggers:
                raise AssertionError(f"control trigger is missing {watched}")

        extracted = base / "extracted"
        run("dpkg-deb", "-x", with_kernel_deb, extracted)
        executable_paths = (
            "usr/bin/pve-oci-import",
            "usr/bin/pve-microvm-template",
            "usr/share/pve-microvm/microvm-guest-agent",
            "usr/bin/pve-microvm-share",
            "usr/bin/pve-microvm-9p",
            "usr/bin/pve-microvm-ssh-agent",
            "usr/bin/pve-microvm-run",
            "usr/bin/pve-microvm-bench",
            "usr/share/pve-microvm/pve-microvm-patch",
            "usr/share/pve-microvm/microvm-init",
            "usr/share/pve-microvm/microvm-setup",
        )
        library_paths = (
            "usr/share/pve-microvm/MicroVM.pm",
            "usr/share/pve-microvm/microvm-guest-agent.service",
            "usr/share/pve-microvm/lib/project-tmp.sh",
            "usr/share/pve-microvm/lib/vm-safety.sh",
            "usr/share/pve-microvm/lib/dispose-vm.pl",
            "usr/share/pve-microvm/ui/pve-microvm.js",
            "usr/share/pve-microvm/ui/pve-microvm.css",
            "usr/lib/systemd/system/pve-microvm-early.service",
        )
        for relative in executable_paths:
            assert_mode(extracted, relative, 0o755)
        for relative in library_paths:
            assert_mode(extracted, relative, 0o644)

        make_dest = base / "make-install"
        run("make", "install", f"DESTDIR={make_dest}", cwd=checkout, env=env)
        run(
            "make",
            "-f",
            "debian/rules",
            "override_dh_auto_install",
            f"PVE_MICROVM_KERNEL_DIR={kernel_dir}",
            cwd=checkout,
            env=env,
        )
        make_tree = tree(make_dest)
        debian_tree = tree(checkout / "debian" / "pve-microvm")
        if make_tree != debian_tree:
            raise AssertionError(
                "install trees differ\n"
                f"make only: {sorted(set(make_tree) - set(debian_tree))}\n"
                f"debian only: {sorted(set(debian_tree) - set(make_tree))}"
            )

        for artifact in ("vmlinuz-microvm", "initrd-microvm", "kernel-config"):
            path = kernel_dir / artifact
            original = path.read_bytes()
            path.unlink()
            missing = run("make", "deb", cwd=checkout, env=env | {"REQUIRE_KERNEL": "1"}, ok=False)
            if "ERROR: required kernel artifact is missing or empty:" not in missing.stdout:
                raise AssertionError(f"missing {artifact} did not fail closed: {missing.stdout}")
            path.write_bytes(b"")
            empty = run("make", "deb", cwd=checkout, env=env | {"REQUIRE_KERNEL": "1"}, ok=False)
            if "ERROR: required kernel artifact is missing or empty:" not in empty.stdout:
                raise AssertionError(f"empty {artifact} did not fail closed: {empty.stdout}")
            path.write_bytes(original)


def test_public_hygiene() -> None:
    if (ROOT / "docs" / "pve-microvm-demo.gif").exists():
        raise AssertionError("docs/pve-microvm-demo.gif must not exist")
    forbidden = frozenset((
        "8bfaf48e08f8f0106e1174c408fe9c2bf80f36a346c9cb7af2dfd853692696e8",
        "fd314ebed0536fe47adb1522051643f55a1a3735c175d316f87185b8223c9b08",
        "0a0cb8f1a92f886ba5e98d9df3474592d3ab4c850461252d687647ee9066ea3d",
        "84b935d62cc1434339cc842a3be26fd8e43b912bc61fbe25fd012fe2a79c8659",
        "e811a101073a3bf4babd4fa4512546371b9b3f95699d515a7a5a02254b5b58fc",
        "94ff02d7308a3f41e5f9525f8328b5c6dc6c5a154d8598283bd9187bbe4d1b67",
        "f3992987b79b32b033b36c88a3a18d8f73a15a1a5b187ca4c1fbd53edc30548d",
        "5f05f547c5fb011653e32d01475f07a94fbdeb5b94847d80cca0da341a9d10ed",
        "35a18ae02de07af447330d5b207c33db50e52ff4e9281aa9c73906e63e3df009",
        "2b77ad3ad8a3003a273633ce5f0ea96eedd7b52da3fcff07c3615d2460e912e8",
    ))
    failures: list[str] = []
    generic = re.compile(r"@gmail\.com", re.IGNORECASE)
    token = re.compile(r"[a-z0-9_-]{3,}")
    prefix = b"pve-microvm-hygiene-v1:"
    for path in tracked_files():
        try:
            raw = path.read_bytes()
            if b"\0" in raw:
                continue
            lines = raw.decode("utf-8").lower().splitlines()
        except (OSError, UnicodeDecodeError):
            continue
        for line_number, line in enumerate(lines, 1):
            hit = generic.search(line) is not None
            if not hit:
                hit = any(
                    hashlib.sha256(prefix + value.encode("utf-8")).hexdigest() in forbidden
                    for value in token.findall(line)
                )
            if hit:
                failures.append(f"{path.relative_to(ROOT)}:{line_number}")
    if failures:
        raise AssertionError("\n".join(failures))


def test_valgrind_child_tracing() -> None:
    if os.environ.get("PVE_MICROVM_UNDER_VALGRIND") == "1":
        return
    if not shutil.which("valgrind"):
        print("skip - valgrind is not installed")
        return
    run("bash", ROOT / "scripts" / "test-profile.sh", "--check-child-tracing")


def test_kernel_builder_guards() -> None:
    script = ROOT / "kernel" / "build-kernel.sh"
    with tempfile.TemporaryDirectory(prefix="pve-microvm-kernel-test-") as temporary:
        temporary = str(Path(temporary).resolve())
        project_root = Path(temporary) / "pve-microvm"
        env = clean_project_env(project_root)
        cases = (
            ("unknown option", ("--unknown-option",)),
            ("missing version", ("--version",)),
            ("missing output", ("--output",)),
            ("invalid version", ("--version", "6.12.x")),
        )
        for label, arguments in cases:
            result = run("bash", script, *arguments, env=env, ok=False)
            if "unbound variable" in result.stdout:
                raise AssertionError(f"{label} failed under set -u: {result.stdout}")

        restricted_bin = Path(temporary) / "restricted-bin"
        restricted_bin.mkdir()
        commands = (
            "bash", "cut", "mkdir", "mktemp", "rm", "cat", "dirname", "pwd",
            "realpath", "readlink", "file", "grep", "tr", "make",
        )
        for command in commands:
            actual = shutil.which(command)
            if actual:
                (restricted_bin / command).symlink_to(actual)
        cleanup_env = env | {"PATH": str(restricted_bin)}
        result = run("bash", script, "--version", "6.12.113", env=cleanup_env, ok=False)
        if "ERROR: missing build tool: gcc" not in result.stdout:
            raise AssertionError(f"wrong restricted-PATH failure: {result.stdout}")
        leaked = list((project_root / "build").glob("kernel-work.*"))
        if leaked:
            raise AssertionError(f"kernel work directory survived cleanup: {leaked}")

        outside = Path(temporary) / "outside"
        outside.mkdir()
        escaped = run("bash", script, "--output", outside / "vmlinuz", env=env, ok=False)
        if "strictly below the project build directory" not in escaped.stdout:
            raise AssertionError(f"outside output was not rejected: {escaped.stdout}")

        linked_parent = project_root / "build" / "linked-parent"
        linked_parent.symlink_to(outside, target_is_directory=True)
        symlinked = run("bash", script, "--output", linked_parent / "vmlinuz", env=env, ok=False)
        if "parent contains a symlink component" not in symlinked.stdout:
            raise AssertionError(f"symlinked output parent was not rejected: {symlinked.stdout}")

        mock_bin = Path(temporary) / "mock-bin"
        mock_bin.mkdir()
        for command in ("bash", "cut", "mkdir", "mktemp", "rm", "cat", "dirname", "pwd",
                        "realpath", "readlink", "grep", "tr"):
            actual = shutil.which(command)
            if actual:
                (mock_bin / command).symlink_to(actual)
        for command in ("make", "gcc", "flex", "bison", "bc"):
            (mock_bin / command).write_text("#!/bin/sh\nexit 0\n")
            (mock_bin / command).chmod(0o755)
        (mock_bin / "busybox").write_text(
            "#!/bin/sh\n"
            "if [ \"$1\" = --list ]; then\n"
            "  printf '%s\\n' sh mount umount switch_root findfs\n"
            "fi\n"
        )
        (mock_bin / "file").write_text("#!/bin/sh\necho 'statically linked'\n")
        (mock_bin / "wget").write_text("#!/bin/sh\nexit 1\n")
        for command in ("busybox", "file", "wget"):
            (mock_bin / command).chmod(0o755)
        preflight = run(
            "bash", script, "--version", "6.12.113",
            env=env | {"PATH": str(mock_bin)}, ok=False,
        )
        if "ERROR: BusyBox is missing required applet" in preflight.stdout:
            raise AssertionError(preflight.stdout)
        if "ERROR: failed to download kernel" not in preflight.stdout:
            raise AssertionError(f"mock BusyBox did not reach download: {preflight.stdout}")

    source = script.read_text()
    cleanup_contracts = (
        "trap cleanup EXIT",
        'rm -rf -- "$BUILD_DIR"',
        '"$TARBALL.tmp.$$"',
        'mv -f -- "$DOWNLOAD_TMP" "$TARBALL"',
        "apt install busybox-static",
        'file -L "$BUSYBOX"',
        'EXPLICIT_ROOT=0',
        'INIT_BIN=/sbin/init',
        'case "$param" in',
        'exec switch_root /mnt "$INIT_BIN"',
    )
    for fragment in cleanup_contracts:
        if fragment not in source:
            raise AssertionError(f"kernel builder is missing safety contract: {fragment}")
    if "busybox.net" in source or "curl -sL" in source:
        raise AssertionError("kernel builder still downloads an unverified BusyBox")
    if "for candidate in /dev/vda /dev/sda /dev/sda1; do" not in source:
        raise AssertionError("root-device fallback must be limited to vda, sda and sda1")

    begin = source.index("# Parse the kernel command line.")
    end = source.index('if [ -n "$ROOT_DEV" ] && [ -b "$ROOT_DEV" ]; then', begin)
    parser = source[begin:end]
    parser = parser.replace("$(cat /proc/cmdline)", '$(printf \'%s\\n\' "$CMDLINE")', 1)
    parser = parser.replace("sleep 0.2", ":")
    report = parser + '\nprintf "%s|%s|%s|%s\\n" "$WAIT_ITERS" "$INIT_BIN" "$EXPLICIT_ROOT" "$ROOT_DEV"\n'
    cases = (
        ("root=/dev/vda rootwait", "100|/sbin/init|1|/dev/vda"),
        ("rootwait root=/dev/vda", "100|/sbin/init|1|/dev/vda"),
        ("root=/dev/vda rootwait init=/sbin/custom-init", "100|/sbin/custom-init|1|/dev/vda"),
    )
    for command_line, expected in cases:
        result = run("sh", "-c", report, env=os.environ | {"CMDLINE": command_line})
        if result.stdout.strip() != expected:
            raise AssertionError(f"{command_line}: expected {expected}, got {result.stdout.strip()}")

    missing_root = report.replace('[ -b "$ROOT_DEV" ] && break', "false")
    missing_root = missing_root.replace(
        '[ -b "$candidate" ] && break', '[ "$candidate" = /dev/sda ] && break'
    )
    missing_root = missing_root.replace(
        'if [ -b "$candidate" ]; then', 'if [ "$candidate" = /dev/sda ]; then'
    )
    result = run("sh", "-c", missing_root, env=os.environ | {"CMDLINE": "root=/dev/vda"})
    if result.stdout.strip() != "25|/sbin/init|1|/dev/vda":
        raise AssertionError(f"explicit missing root fell back: {result.stdout.strip()}")


def test_release_checksum() -> None:
    workflow = (ROOT / ".github" / "workflows" / "build.yml").read_text()
    required = (
        "curl -fsSLO --retry 3",
        "9229ccc6d17bb282039ad4a69abb16dcb887a5bce567c075d731d9b3c7ad8eaf",
        "sha256sum -c -",
        "REQUIRE_KERNEL: '1'",
        "dpkg-parsechangelog -S Version | cut -d- -f1",
        'test "v${pkg_ver}" = "${RELEASE_TAG}"',
        "needs: [test, build-kernel, build-deb]",
        "tag_name: ${{ env.RELEASE_TAG }}",
    )
    missing = [fragment for fragment in required if fragment not in workflow]
    if workflow.count("Verify release tag matches debian/changelog") != 2:
        raise AssertionError("tag/version guard must be present in both test and build-deb jobs")
    if missing:
        raise AssertionError(f"release hardening is incomplete: {missing}")


def test_actions_cleanup_active_runs() -> None:
    import textwrap

    workflow = (ROOT / '.github/workflows/prune-actions-artifacts.yml').read_text()
    source = textwrap.dedent(workflow.split('          script: |\n', 1)[1])
    harness = r'''
const assert = require('node:assert/strict');
const source = process.argv[1];
const execute = new (Object.getPrototypeOf(async function(){}).constructor)(
    'github', 'context', 'core', 'process', source);
async function check(snapshot, current, unknown = false) {
    const now = new Date().toISOString(), old = '2020-01-01T00:00:00Z';
    const deleted = {artifacts: [], caches: [], runs: []};
    const rows = {
        runs: [
            {id: 99, status: 'in_progress', created_at: now, workflow_id: 2},
            {id: 1, status: snapshot, created_at: old, workflow_id: 1},
            {id: 2, status: 'completed', created_at: old, workflow_id: 1},
            {id: 3, status: 'completed', created_at: now, workflow_id: 1},
        ],
        artifacts: [
            {id: 101, workflow_run: {id: 1}, created_at: old, expired: true},
            {id: 102, workflow_run: {id: 2}, created_at: old},
            {id: 103, created_at: old, expired: true},
        ],
        caches: [{id: 201, created_at: old, last_accessed_at: old}],
    };
    const actions = {
        listWorkflowRunsForRepo: 'runs', listArtifactsForRepo: 'artifacts',
        getActionsCacheList: 'caches',
        getWorkflowRun: async ({run_id}) => {
            if (run_id === 1 && unknown) throw new Error('API unavailable');
            return {data: {status: run_id === 1 ? current : 'completed'}};
        },
        deleteArtifact: async ({artifact_id}) => deleted.artifacts.push(artifact_id),
        deleteActionsCacheById: async ({cache_id}) => deleted.caches.push(cache_id),
        deleteWorkflowRun: async ({run_id}) => deleted.runs.push(run_id),
    };
    await execute({rest: {actions}, paginate: async key => rows[key]},
        {repo: {owner: 'example', repo: 'test'}, runId: 99},
        {warning: () => {}, notice: () => {}},
        {env: {KEEP_RUNS: '1', KEEP_CACHES: '1', RETENTION_DAYS: '7'}});
    const protectedRun = snapshot !== 'completed' || current !== 'completed' || unknown;
    assert.deepEqual(deleted.artifacts.sort(), protectedRun ? [102] : [101, 102]);
    assert.deepEqual(deleted.caches, protectedRun ? [] : [201]);
    assert.deepEqual(deleted.runs.sort(), protectedRun ? [2] : [1, 2]);
}
(async () => {
    await check('in_progress', 'in_progress');
    await check('queued', 'queued');
    await check('completed', 'in_progress');
    await check('completed', 'queued');
    await check('completed', 'completed', true);
    await check('completed', 'completed');
    console.log('Cleanup: active, queued, rerun and unknown owners protected; idle pruning passes');
})().catch(error => { console.error(error); process.exitCode = 1; });
'''
    run('node', '-e', harness, source)


def main() -> None:
    tests = (
        test_actions_cleanup_active_runs,
        test_packaging_parity,
        test_public_hygiene,
        test_valgrind_child_tracing,
        test_kernel_builder_guards,
        test_release_checksum,
    )
    for test in tests:
        test()
        print(f"ok - {test.__name__}")


if __name__ == "__main__":
    main()
