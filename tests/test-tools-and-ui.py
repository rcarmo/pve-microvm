#!/usr/bin/env python3
"""Focused executable regressions for shell tools, safety helpers and UI callbacks."""
from __future__ import annotations

import json
import os
from pathlib import Path
import re
import socket
import stat
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
if not os.environ.get("PVE_MICROVM_RUN_DIR"):
    raise SystemExit(subprocess.run([
        "bash", str(ROOT / "tools/pve-microvm-env.sh"), "--exec", "tests",
        sys.executable, *sys.argv,
    ]).returncode)
os.chdir(ROOT)

ISOLATED = tempfile.TemporaryDirectory(prefix="pve-mvm-", dir="/tmp")
RUNTIME_BASE = Path(ISOLATED.name)
RUNTIME_DIR = RUNTIME_BASE / "runtime"
QEMU_RUN_DIR = RUNTIME_BASE / "qemu"
RUNTIME_DIR.mkdir(mode=0o700)
QEMU_RUN_DIR.mkdir(mode=0o700)
os.environ.update(PVE_MICROVM_RUNTIME_DIR=str(RUNTIME_DIR),
                  PVE_MICROVM_QEMU_RUN_DIR=str(QEMU_RUN_DIR))
PRODUCTION_RUNTIME = Path("/var/run/pve-microvm")
try:
    production_before = (PRODUCTION_RUNTIME.stat().st_mtime_ns,
                         sorted(p.name for p in PRODUCTION_RUNTIME.iterdir()))
except FileNotFoundError:
    production_before = None


def run(*args, env=None, check=True, input_text=None, timeout=20):
    result = subprocess.run(args, cwd=ROOT, env=env or os.environ.copy(), text=True,
                            input=input_text, capture_output=True, timeout=timeout)
    if check and result.returncode:
        raise AssertionError((args, result.returncode, result.stdout, result.stderr))
    return result


def make_mock_qm(directory: Path, status="status: stopped"):
    qm = directory / "qm"
    qm.write_text("#!/bin/sh\n"
                  "case \"$1\" in\n"
                  " status) echo '" + status + "' ;;\n"
                  " config) echo 'machine: microvm' ;;\n"
                  " *) exit 0 ;;\n"
                  "esac\n")
    qm.chmod(0o755)
    return qm


# Syntax and UI source contracts.
run("node", "--check", "ui/pve-microvm.js")
ui = Path("ui/pve-microvm.js").read_text()
assert "var cmd = 'pve-microvm-template'" in ui
assert "' --flag '" not in ui  # flags are generated explicitly, never via a guessed cmd query
assert ui.count("guestType: 'qemu'") == 2
assert "rec.set(" not in ui and "rec.commit(" not in ui
assert "window.open('about:blank'" not in ui
assert "String(sel[0].data.id || '')" in ui
assert "return /^microvm(?:$|,)/.test(String(machine));" in ui
assert "PVE.Utils.openConsoleWindow('xtermjs', 'shell', undefined, node)" in ui
assert "navigator.clipboard && navigator.clipboard.writeText" in ui
assert "navigator.clipboard.writeText(cmd)" in ui
handler = ui[ui.index("handler: function (createButton)"):ui.index("},\n                    {\n                        text: 'Cancel'")]
for field in ("image", "vmid", "name", "storage", "memory", "disk-size", "profile", "cores"):
    assert f"' --{field} '" in handler
assert "Number(memory) >= 64 && Number(memory) <= 65536" in handler
assert "Number(cores) >= 1 && Number(cores) <= 128" in handler
assert "allowDecimals: false" in ui and "regex: /^[1-9][0-9]*[KMGT]?$/," in ui

# Execute the actual registered UI callbacks in Node with an Ext/PVE fixture.
node_fixture = r'''
const fs = require('fs'), vm = require('vm');
const assertions = require('assert');
const created = [], classes = {};
const listeners = {};
const menuItems = [];
function makeClass() { return function C() {}; }
function field(name, value) { return { name, getValue(){ return value; } }; }
function windowConfig(config) {
  const fields = (config.items || []).filter(x => x && x.name).map(x => field(x.name, x.xtype === "checkbox" ? x.checked : x.value));
  const ons = {};
  return {
    ...config, destroyed: false, fields,
    query(sel){ return sel === 'field' ? fields : []; },
    down(sel){ if (sel === '[name=node]') return {on(){}}; return {setNodename(){}}; },
    on(){}, show(){}, close(){ this.destroyed = true; }, destroy(){},
  };
}
function extCreate(name, config) {
  if (name === 'PVE.window.Clone') { const win = {name, config, show(){}}; created.push(win); return win; }
  const win = windowConfig(config); created.push(win); return win;
}
function installClass(name) {
  const C = makeClass(); C.prototype.initComponent = function(){};
  classes[name] = C;
  return C;
}
['PVE.qemu.MachineInputPanel','PVE.qemu.CreateWizard','PVE.qemu.HardwareView','PVE.qemu.MachineEdit',
 'PVE.qemu.Config','PVE.qemu.Summary','Proxmox.panel.GuestStatusView','PVE.qemu.Options',
 'PVE.qemu.CmdMenu','PVE.menu.TemplateMenu','PVE.button.ConsoleButton','PVE.node.CmdMenu'].forEach(installClass);
const Cmd = classes['PVE.qemu.CmdMenu'];
Cmd.prototype.initComponent = function(){ this.add = x => menuItems.push(x); this.pveSelNode = {data: {tags:'microvm',type:'qemu',template:true,status:'running',vmid:101,node:'node1',name:'vm'}}; };
const Tpl = classes['PVE.menu.TemplateMenu'];
Tpl.prototype.initComponent = function(){ this.add = x => menuItems.push(x); this.items={each(){}}; this.pveSelNode={data:{tags:'microvm',type:'qemu',template:true,vmid:101,node:'node1'}}; };
const NodeMenu = classes['PVE.node.CmdMenu'];
NodeMenu.prototype.initComponent = function(){ this.nodename='node1'; this.items={each(fn){ fn({itemId:'createvm'},0); }}; this.insert=(i,item)=>menuItems.push(item); };
const Options = classes['PVE.qemu.Options'];
let optionsRecordData = {key:'bios', value:'seabios'}, optionLoad, optionCol;
Options.prototype.initComponent = function(){
  const machine={get(k){return k==='value'?'microvm':undefined;}};
  const record={get(k){return optionsRecordData[k];}, set(k,v){optionsRecordData[k]=v;}, commit(){throw Error('mutated record');}};
  const store={findRecord(){return machine;},on(n,cb){if(n==='load') optionLoad=cb;},getCount(){return 1;},each(){}};
  optionCol={dataIndex:'value',renderer(v){return 'RAW:'+v;}};
  this.getStore=()=>store; this.getColumnManager=()=>({getColumns:()=>[optionCol]}); this.columns=[optionCol]; this.on=(n,cb)=>{if(n==='afterrender') cb();};
};
let cloneCount=0, consoleArgs=null, copied=null, apiFailure=false, lastAlert;
const PVE={Utils:{
  get_object_icon_class(){return '';},
  openConsoleWindow(){consoleArgs=[...arguments];},
  openDefaultConsoleWindow(){},
}, data:{}, qemu:{MachineInputPanel:classes['PVE.qemu.MachineInputPanel'],CreateWizard:classes['PVE.qemu.CreateWizard'],HardwareView:classes['PVE.qemu.HardwareView'],MachineEdit:classes['PVE.qemu.MachineEdit'],Config:classes['PVE.qemu.Config'],Summary:classes['PVE.qemu.Summary'],Options:Options,CmdMenu:Cmd},
 menu:{TemplateMenu:Tpl}, button:{ConsoleButton:classes['PVE.button.ConsoleButton']}, node:{CmdMenu:NodeMenu}};
const Proxmox={Utils:{API2Request(opts){ if(apiFailure) opts.failure&&opts.failure(); else if(opts.url==='/cluster/nextid') opts.success({result:{data:101}}); }}, panel:{GuestStatusView:classes['Proxmox.panel.GuestStatusView']}};
const context={
 console, PVE, Proxmox,
 Ext:{ClassManager:{get:n=>classes[n]}, state:{Manager:{get(){return {vms:{'VM.Clone':1},nodes:{'Sys.Console':1}};}}},
      create:extCreate, createWidget:extCreate, htmlEncode:s=>s,
      Msg:{alert(title){lastAlert=title;},show(){}},
      ComponentQuery:{query(){return [];}}}, Object:{},
 document:{createElement(){return {style:{},appendChild(){},insertBefore(){}};},head:{appendChild(){}},querySelector(){return null;}},
 navigator:{clipboard:{writeText(s){copied=s;}}}, gettext:s=>s, setInterval(fn){fn();return 1;},clearInterval(){}, window:{location:{href:'http://fixture/'}},
};
context.window.window=context.window; context.window.PVE=PVE;
vm.runInNewContext(fs.readFileSync('ui/pve-microvm.js','utf8'),context,{filename:'pve-microvm.js'});
// Patched prototypes must be registered and executable.
new Cmd().initComponent();
const serial=menuItems.find(x=>x.text&&x.text.indexOf('Serial Console')>=0); assertions.ok(serial); serial.handler(); assertions.deepEqual(consoleArgs,['xtermjs','kvm',101,'node1','vm']);
const clone=menuItems.find(x=>x.text&&x.text.indexOf('Clone microvm')>=0); assertions.ok(clone); clone.handler();
assertions.equal(created.find(x=>x.name==='PVE.window.Clone').config.guestType,'qemu');
new Options().initComponent(); optionLoad(); assertions.equal(optionsRecordData.value,'seabios'); assertions.equal(optionCol.renderer('seabios',{}, {get(){return 'bios';}}),'RAW:seabios (n/a for microvm)');
new Tpl().initComponent();
new NodeMenu().initComponent(); const create=menuItems.find(x=>x.itemId==='createmicrovm'); assertions.ok(create); create.handler();
const createWin=created.find(x=>x.title && x.title.indexOf('Create µVM')>=0); assertions.ok(createWin);
const intro=createWin.items[0];
assertions.equal(intro.xtype,'component');
assertions.equal(intro.cls,'pve-microvm-create-intro');
assertions.match(intro.html,/Create a microvm from an OCI container image/);
const createButton=createWin.buttons.find(x=>x.text==='Create');
createWin.fields.find(x=>x.name==='vmid').getValue=()=>99; createButton.handler({setDisabled(){}}); assertions.equal(created.filter(x=>x.title&&x.title.indexOf('Create µVM')>=0).length,1);
createWin.destroyed=false; createWin.fields.find(x=>x.name==='vmid').getValue=()=>101; createButton.handler({setDisabled(){}});
assertions.equal(lastAlert, 'Trusted OCI image required');
assertions.ok(!createWin.destroyed);
createWin.fields.find(x=>x.name==='trustImage').getValue=()=>true;
createButton.handler({setDisabled(){}});
const handoff=created.find(x=>x.title==='⚡ Create µVM 101'); assertions.ok(handoff);
const preview=handoff.items[0];
assertions.equal(preview.xtype,'textarea');
assertions.equal(preview.readOnly,true);
assertions.equal(preview.fieldLabel,'Run this command on node node1');
assertions.match(preview.value,/^pve-microvm-template --image 'debian:trixie-slim' .* --trust-image$/);
const copy=handoff.buttons.find(x=>x.text==='Copy Command'); copy.handler();
assertions.equal(copied,preview.value);
const shell=handoff.buttons.find(x=>x.text==='Open Node Shell'); shell.handler(); assertions.equal(consoleArgs[1],'shell'); assertions.equal(consoleArgs[3],'node1');
console.log('UI callback fixture passed');
'''
run("node", "-e", node_fixture)

runner = Path("tools/pve-microvm-run").read_text()
assert 'qm guest exec "$VMID" --timeout "$EXEC_TIMEOUT" -- "${CMD_ARGS[@]}"' in runner
python = runner.split('python3 -S -c "', 1)[1].rsplit('"', 1)[0]
for response, expected in [("{\"exitcode\":7}", 7), ("{\"exited\":1,\"signal\":9}", 137), ("noise\n{}", 1)]:
    result = subprocess.run(["python3", "-S", "-c", python], input=response, text=True,
                            capture_output=True, timeout=30)
    assert result.returncode == expected, (response, result.returncode, result.stderr)
result = run(str(ROOT / "tools/pve-microvm-run"), "--badflag", check=False)
assert result.returncode != 0 and "unknown option" in result.stderr
assert ">= 64" in ui and "<= 65536" in ui and "999999999" in ui

# Fail-closed mount cleanup, escaped spaces, and parser failures.
safety = Path("tools/lib/vm-safety.sh").read_text()
assert "pve_microvm_validate_vmid()" in safety
assert "pve_microvm_prepare_rootfs_dirs()" in safety
assert "pve_microvm_assert_no_mounts_under()" in safety
with tempfile.TemporaryDirectory(prefix="mount space ") as td:
    work = Path(td) / "root"
    work.mkdir()
    sentinel = work / "sentinel"
    sentinel.write_text("keep")
    escaped = str(work).replace(" ", r"\x20")
    command = f'''source tools/lib/vm-safety.sh
findmnt() {{ printf '%s\\n' '{escaped}/rootfs'; }}
pve_microvm_cleanup_workdir '{work}' ''
'''
    run("bash", "-c", command)
    assert sentinel.exists()
with tempfile.TemporaryDirectory() as td:
    work = Path(td); sentinel = work / "sentinel"; sentinel.write_text("keep")
    mock = Path(td) / "python3"; mock.write_text("#!/bin/sh\nexit 9\n"); mock.chmod(0o755)
    env = dict(os.environ, PATH=f"{td}:{os.environ['PATH']}")
    command = f'''source tools/lib/vm-safety.sh
findmnt() {{ printf '/not/a/mount\\n'; }}
pve_microvm_cleanup_workdir '{work}' ''
'''
    run("bash", "-c", command, env=env)
    assert sentinel.exists()
with tempfile.TemporaryDirectory(prefix="wörk dir ") as td:
    work = Path(td) / "root"
    work.mkdir()
    sentinel = work / "sentinel"
    sentinel.write_text("keep")
    escaped = str(work).replace("ö", r"\xc3\xb6").replace(" ", r"\x20")
    command = f'''source tools/lib/vm-safety.sh
findmnt() {{ printf '%s\\n' '{escaped}/rootfs'; }}
pve_microvm_cleanup_workdir '{work}' ''
'''
    run("bash", "-c", command)
    assert sentinel.exists()
with tempfile.TemporaryDirectory() as td:
    root = Path(td) / "rootfs"; root.mkdir(); (root / "outside").mkdir()
    (root / "etc").symlink_to("../../outside", target_is_directory=True)
    result = run("bash", "-c", f"source tools/lib/vm-safety.sh; pve_microvm_prepare_rootfs_dirs '{root}' etc/systemd", check=False)
    assert result.returncode != 0 and "unsafe rootfs" in result.stderr

# Rootfs paths follow OCI-style symlinks, but only when confinement is preserved.
with tempfile.TemporaryDirectory() as td:
    root = Path(td) / "rootfs"; root.mkdir()
    (root / "usr/bin").mkdir(parents=True)
    (root / "usr/sbin").mkdir()
    (root / "usr/lib").mkdir()
    (root / "bin").symlink_to("usr/bin", target_is_directory=True)
    (root / "sbin").symlink_to("usr/sbin", target_is_directory=True)
    (root / "lib").symlink_to("usr/lib", target_is_directory=True)
    run("bash", "-c", f"source tools/lib/vm-safety.sh; pve_microvm_prepare_rootfs_dirs '{root}' bin/tools sbin/init.d lib/modules")
    assert (root / "usr/bin/tools").is_dir()
    assert (root / "usr/sbin/init.d").is_dir()
    assert (root / "usr/lib/modules").is_dir()
    run("bash", "-c", f"source tools/lib/vm-safety.sh; pve_microvm_assert_rootfs_file_target '{root}' sbin/init")
with tempfile.TemporaryDirectory() as td:
    root = Path(td) / "rootfs"; root.mkdir(); (root / "var").mkdir()
    (root / "var/run").symlink_to("/run", target_is_directory=True)
    run("bash", "-c", f"source tools/lib/vm-safety.sh; pve_microvm_prepare_rootfs_dirs '{root}' var/run/lock")
    assert (root / "run/lock").is_dir()
    (root / "run/existing").mkdir()
    run("bash", "-c", f"source tools/lib/vm-safety.sh; pve_microvm_prepare_rootfs_dirs '{root}' var/run/existing")
with tempfile.TemporaryDirectory() as td:
    root = Path(td) / "rootfs"; root.mkdir(); (root / "var").mkdir(); (root / "run").mkdir()
    (root / "var/run").symlink_to("../run", target_is_directory=True)
    run("bash", "-c", f"source tools/lib/vm-safety.sh; pve_microvm_prepare_rootfs_dirs '{root}' var/run/subdir")
    assert (root / "run/subdir").is_dir()
for target, name in [("../../outside", "etc"), ("../../../tmp", "var/log"), ("loop", "loop")]:
    with tempfile.TemporaryDirectory() as td:
        root = Path(td) / "rootfs"; root.mkdir()
        if name == "var/log": (root / "var").mkdir()
        link = root / name
        link.symlink_to(target, target_is_directory=True)
        result = run("bash", "-c", f"source tools/lib/vm-safety.sh; pve_microvm_prepare_rootfs_dirs '{root}' '{name}/child'", check=False)
        assert result.returncode != 0, (name, result.stdout, result.stderr)
with tempfile.TemporaryDirectory() as td:
    root = Path(td) / "rootfs"; root.mkdir(); (root / "sbin").mkdir()
    (root / "sbin/init").symlink_to("microvm-init")
    result = run("bash", "-c", f"source tools/lib/vm-safety.sh; pve_microvm_assert_rootfs_file_target '{root}' sbin/init", check=False)
    assert result.returncode != 0

# VM-bound state uses isolated paths; stop verifies process identity.
ssh_tool = ROOT / "tools/pve-microvm-ssh-agent"
assert "selectors.DefaultSelector" in ssh_tool.read_text() and "threading" not in ssh_tool.read_text()
assert run(str(ssh_tool), "08", check=False).returncode != 0
foreign = subprocess.Popen(["sleep", "30"])
starttime = subprocess.check_output(["python3", "-S", "-c", "import sys; p=open('/proc/'+sys.argv[1]+'/stat').read(); print(p.rsplit(') ',1)[1].split()[19])", str(foreign.pid)], text=True).strip()
pidfile = RUNTIME_DIR / "987654321-ssh-agent.pid"
pidfile.write_text(json.dumps({"pid": foreign.pid, "starttime": str(int(starttime) + 1), "vmid": 987654321, "cid": 987655321, "port": 2222}) + "\n")
try:
    stopped = run(str(ssh_tool), "987654321", "--stop", check=False)
    assert stopped.returncode == 0 and foreign.poll() is None and not pidfile.exists()
finally:
    foreign.terminate(); foreign.wait(timeout=15)

# Real UNIX socketpair relay data and half-close semantics at the selector layer.
ssh_python = ssh_tool.read_text().rsplit("python3 -S -c '\n", 1)[1].split("\n' \"$CID\"", 1)[0]
relay_test = r'''
import selectors, socket, tempfile, os, time
''' + ssh_python[:ssh_python.index("signal.signal(")].replace(
    'expected_cid, port, agent_path = int(sys.argv[1]), int(sys.argv[2]), sys.argv[3]',
    'expected_cid, port, agent_path = 42, 2222, sys.argv[1]').replace(
    'qemu_pid, qemu_starttime = int(sys.argv[4]), sys.argv[5]',
    'qemu_pid, qemu_starttime = os.getpid(), "test"').replace(
    'state_path, vmid = sys.argv[6], int(sys.argv[7])',
    'state_path, vmid = "/nonexistent", 100')
# The production registration logic is exercised with a real socketpair.
relay_test += r'''
left, guest = socket.socketpair()
right, agent_peer = socket.socketpair()
left.setblocking(False); guest.setblocking(False); right.setblocking(False); agent_peer.setblocking(False)
session = {"vsock": guest, "unix": right, "peer": {guest:right,right:guest},
           "buffers":{guest:bytearray(),right:bytearray()},"eof":set(),"shutdown":set(),"last":time.monotonic()}
sessions[guest]=session; sessions[right]=session
selector.register(guest, selectors.EVENT_READ, ("stream",guest)); selector.register(right,selectors.EVENT_READ,("stream",right))
left.sendall(b'request')
for key,mask in selector.select(1):
    sock=key.data[1]
    data=sock.recv(16384)
    session["buffers"][session["peer"][sock]].extend(data); interests(session["peer"][sock])
for key,mask in selector.select(1):
    sock=key.data[1]
    if mask & selectors.EVENT_WRITE:
        sent=sock.send(session["buffers"][sock]); del session["buffers"][sock][:sent]; interests(sock)
assert agent_peer.recv(32)==b'request'
agent_peer.sendall(b'reply')
for key,mask in selector.select(1):
    sock=key.data[1]
    if mask & selectors.EVENT_READ:
        data=sock.recv(16384); session["buffers"][session["peer"][sock]].extend(data); interests(session["peer"][sock])
for key,mask in selector.select(1):
    sock=key.data[1]
    if mask & selectors.EVENT_WRITE:
        sent=sock.send(session["buffers"][sock]); del session["buffers"][sock][:sent]; interests(sock)
assert left.recv(32)==b'reply'
left.shutdown(socket.SHUT_WR)
for key,mask in selector.select(1):
    if mask & selectors.EVENT_READ:
        sock=key.data[1]
        data=sock.recv(16384)
        assert data == b''
        finish_half_close(session,sock)
assert agent_peer.recv(1)==b''
try: selector.get_key(guest); raise AssertionError('EOF socket remained readable')
except KeyError: pass
start=time.process_time(); time.sleep(.25); cpu=time.process_time()-start
assert cpu < .05, cpu
for s in (left,guest,right,agent_peer): s.close()
selector.close()
'''
with tempfile.NamedTemporaryFile() as agent_file:
    run("python3", "-S", "-c", relay_test, agent_file.name)

# Unauthorized CIDs are rejected before opening an agent socket.
unauthorized = relay_test[:relay_test.index("\nleft, guest =") ] + r'''
class Closed:
    def __init__(self): self.closed=False
    def close(self): self.closed=True
peer=Closed()
class Listener:
    def accept(self): return peer,(41,2222)
listener=Listener()
accept_one()
assert peer.closed
'''
with tempfile.NamedTemporaryFile() as agent_file:
    run("python3", "-S", "-c", unauthorized, agent_file.name)

# Run the full relay loop on an AF_UNIX stand-in listener to prove it exits when
# either monitored host identity changes, without requiring AF_VSOCK support.
unix_relay = ssh_python.replace("socket.AF_VSOCK, socket.SOCK_STREAM", "socket.AF_UNIX, socket.SOCK_STREAM")
unix_relay = unix_relay.replace("listener.bind((socket.VMADDR_CID_ANY, port))", "listener.bind(sys.argv[9])")
with tempfile.TemporaryDirectory(prefix="pve-mvm-", dir="/tmp") as td:
    td = Path(td)
    agent = td / "agent.sock"; agent.write_text("identity")
    for replacement in (False, True):
        fake_qemu = subprocess.Popen(["sleep", "30"])
        qstart = subprocess.check_output([
            "python3", "-S", "-c",
            "import sys; p=open('/proc/'+sys.argv[1]+'/stat').read(); print(p.rsplit(') ',1)[1].split()[19])",
            str(fake_qemu.pid)], text=True).strip()
        state = td / f"state-{replacement}"
        listener_path = td / f"listener-{replacement}"
        relay = subprocess.Popen(["python3", "-S", "-c", unix_relay,
                                  "42", "2222", str(agent), str(fake_qemu.pid), qstart,
                                  str(state), "100", "marker", str(listener_path)])
        try:
            for _ in range(300):
                if state.exists(): break
                time.sleep(0.05)
            assert state.exists(), relay.poll()
            if replacement:
                next_agent = td / "agent-replaced.sock"
                next_agent.write_text("new identity")
                next_agent.replace(agent)
            else:
                fake_qemu.terminate(); fake_qemu.wait(timeout=15)
            assert relay.wait(timeout=15) == 0
        finally:
            if fake_qemu.poll() is None:
                fake_qemu.terminate(); fake_qemu.wait(timeout=15)
            if relay.poll() is None:
                relay.terminate(); relay.wait(timeout=15)
            listener_path.unlink(missing_ok=True)

# 9p/share operations are stopped-only, locked, and use isolated runtime state.
with tempfile.TemporaryDirectory() as td:
    td_path = Path(td); make_mock_qm(td_path)
    env = dict(os.environ, PATH=f"{td}:{os.environ['PATH']}")
    conf = RUNTIME_DIR / "987654322-9p.conf"
    conf.write_text("a /one mapped-xattr\na.b /two mapped-xattr\n")
    run(str(ROOT / "tools/pve-microvm-9p"), "987654322", "--remove", "a", env=env)
    assert conf.read_text().splitlines() == ["a.b /two mapped-xattr"]
    assert stat.S_IMODE(conf.stat().st_mode) == 0o600
    assert run(str(ROOT / "tools/pve-microvm-9p"), "987654322", str(td_path), "x" * 32,
               env=env, check=False).returncode != 0
    conf.unlink()
    bad_env = dict(env, PATH=f"{td}:{os.environ['PATH']}")
    make_mock_qm(td_path, "status: running")
    assert run(str(ROOT / "tools/pve-microvm-share"), "987654323", td, env=bad_env,
               check=False).returncode != 0

# Daemons close the lifecycle lock descriptor and status/list/stop never block.
with tempfile.TemporaryDirectory() as td:
    td_path = Path(td)
    make_mock_qm(td_path)
    virtiofsd = td_path / "virtiofsd"
    virtiofsd.write_text(f'''#!{sys.executable} -S
import os, signal, socket, sys, time
socket_path = next(arg.split("=", 1)[1] for arg in sys.argv if arg.startswith("--socket-path="))
listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
listener.bind(socket_path)
listener.listen(1)
running = True
def stop(*_):
    global running
    running = False
signal.signal(signal.SIGTERM, stop)
while running:
    time.sleep(0.05)
listener.close()
''')
    virtiofsd.chmod(0o755)
    env = dict(os.environ, PATH=f"{td}:{os.environ['PATH']}")
    vmid = "987654324"
    start = run(str(ROOT / "tools/pve-microvm-share"), vmid, td, env=env, timeout=30)
    assert "virtiofsd started" in start.stdout
    pid = int((RUNTIME_DIR / f"{vmid}-virtiofsd.pid").read_text().split()[0])
    assert not (Path("/proc") / str(pid) / "fd/9").exists()
    assert stat.S_IMODE((RUNTIME_DIR / f".{vmid}-share.lock").stat().st_mode) == 0o600
    assert "Active:" in run(str(ROOT / "tools/pve-microvm-share"), vmid, "--status", env=env, timeout=30).stdout
    assert "9p shares" in run(str(ROOT / "tools/pve-microvm-9p"), vmid, "--list", env=env, timeout=30).stdout or \
        "No 9p shares" in run(str(ROOT / "tools/pve-microvm-9p"), vmid, "--list", env=env, timeout=30).stdout
    run(str(ROOT / "tools/pve-microvm-share"), vmid, "--stop", env=env, timeout=30)

with tempfile.TemporaryDirectory(prefix="pve-mvm-", dir="/tmp") as td:
    td_path = Path(td)
    make_mock_qm(td_path)
    fake_qemu = subprocess.Popen([
        sys.executable, "-S", "-c", "import time; time.sleep(120)", "-id", "987654325"
    ])
    agent_listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    agent_path = td_path / "agent.sock"
    agent_listener.bind(str(agent_path)); agent_listener.listen(1)
    modified = ssh_tool.read_text()
    modified = modified.replace(
        'ENV_HELPER="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/pve-microvm-env.sh"',
        f'ENV_HELPER="{ROOT / "tools/pve-microvm-env.sh"}"')
    modified = modified.replace("socket.AF_VSOCK, socket.SOCK_STREAM", "socket.AF_UNIX, socket.SOCK_STREAM")
    modified = modified.replace("listener.bind((socket.VMADDR_CID_ANY, port))",
                                'listener.bind(os.environ["PVE_MICROVM_TEST_LISTENER"])')
    modified = modified.replace("if address[0] != expected_cid:", "if False:")
    agent_tool = td_path / "pve-microvm-ssh-agent"
    agent_tool.write_text(modified); agent_tool.chmod(0o755)
    qpid = QEMU_RUN_DIR / "987654325.pid"
    qpid.write_text(f"{fake_qemu.pid}\n")
    env = dict(os.environ, PATH=f"{td}:{os.environ['PATH']}", SSH_AUTH_SOCK=str(agent_path),
               PVE_MICROVM_TEST_LISTENER=str(td_path / "listener.sock"))
    try:
        run(str(agent_tool), "987654325", env=env, timeout=30)
        state = RUNTIME_DIR / "987654325-ssh-agent.pid"
        pid = json.loads(state.read_text())["pid"]
        assert not (Path("/proc") / str(pid) / "fd/9").exists()
        assert stat.S_IMODE((RUNTIME_DIR / ".987654325-ssh-agent.lock").stat().st_mode) == 0o600
        run(str(agent_tool), "987654325", "--stop", env=env, timeout=30)
    finally:
        agent_listener.close(); agent_path.unlink(missing_ok=True)
        fake_qemu.terminate(); fake_qemu.wait(timeout=15)

# Profile, setup and specialist preflight contracts.
template = Path("tools/pve-microvm-template").read_text()
assert "EXPLICIT_NO_AGENT=1" in template
assert template.index("case \"$PROFILE\"") < template.index('[ "$EXPLICIT_NO_AGENT" -eq 1 ]')
assert "minimal   — skip package installation and first-boot setup (fastest boot)" in template
assert '[ "$PROFILE" != "minimal" ] && \\\n   ([ -f "$ROOTFS_DIR/usr/bin/apt-get" ] || [ -f "$ROOTFS_DIR/usr/bin/dpkg" ])' in template
assert "qm_list=$(qm list)" in template and 'qm config "$vmid" --current 1' in template
assert "pve_microvm_assert_no_mounts_under" in template
assert template.index("if echo \"$IMAGE\" | grep -qi '^gokrazy'") < template.index("pve_microvm_require_free_id \"$TEMPLATE_VMID\"")
setup = Path("tools/microvm-setup").read_text()
assert 'apt-get update -qq 2>/dev/null || { log "ERROR:' in setup
assert 'qemu-guest-agent install failed' in setup and 'exit 1; }' in setup

# Existing scsi0 is protected unless replace is explicit.
with tempfile.TemporaryDirectory() as td:
    td_path = Path(td)
    qm = td_path / "qm"
    qm.write_text("#!/bin/sh\ncase \"$1\" in status) echo 'status: stopped';; config) echo 'machine: microvm'; echo 'scsi0: local:vm-101-disk-0';; *) exit 99;; esac\n")
    qm.chmod(0o755)
    pve = td_path / "PVE"; pve.mkdir()
    (pve / "Storage.pm").write_text("package PVE::Storage; sub config{return {}} sub storage_check_enabled{return {content=>{images=>1}}} sub storage_info{return {$_[2]=>{enabled=>1,active=>1}}} 1;\n")
    env = dict(os.environ, PATH=f"{td}:{os.environ['PATH']}", PERL5LIB=td)
    result = run(str(ROOT / "tools/pve-oci-import"), "--image", "alpine", "--vmid", "101", env=env, check=False)
    assert result.returncode != 0 and "already has scsi0" in result.stderr

try:
    production_after = (PRODUCTION_RUNTIME.stat().st_mtime_ns,
                        sorted(p.name for p in PRODUCTION_RUNTIME.iterdir()))
except FileNotFoundError:
    production_after = None
assert production_after == production_before, (production_before, production_after)
ISOLATED.cleanup()
print("tool and UI regressions passed")
