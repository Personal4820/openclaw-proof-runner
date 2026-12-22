# Native Windows existing-Gateway pending-restart proof, openclaw/openclaw#230620
$ErrorActionPreference = 'Stop'
if (-not $IsWindows -or $env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_OS -ne 'Windows' -or $env:GITHUB_WORKFLOW -ne 'proof') { exit 2 }
$Head = '28c66cf7b6660882d1ea99782cab7c65f543a3e9'
if ((git rev-parse HEAD).Trim() -ne $Head) { exit 3 }
Write-Output "head $Head"
Write-Output ([System.Environment]::OSVersion.VersionString)
Write-Output (node --version)
$pm = (pnpm --version).Trim()
if ($pm -ne '12.15.0') { exit 4 }
$ErrorActionPreference = 'Continue'
pnpm install --frozen-lockfile --ignore-scripts *> $null
$rc = $LASTEXITCODE
Write-Output "pnpm $pm frozen install exit $rc"
if ($rc -ne 0) { exit 5 }
node scripts/prepare-protocol-validators.mjs *> $null
$rc = $LASTEXITCODE
Write-Output "prepare validators exit $rc"
if ($rc -ne 0) { exit 6 }
$ErrorActionPreference = 'Stop'
@'
import os, sys, json, time, tempfile, shutil, subprocess as sp, socket, http.client
from pathlib import Path

node = shutil.which("node")
cli = [node, "--import", "./scripts/tsx.mjs", "src/entry.ts"]
root = Path(tempfile.mkdtemp(dir=os.environ["RUNNER_TEMP"]))
state = root / "state"
state.mkdir(mode=0o700)
cfg = state / "openclaw.json"
port = 46200
env = {k: os.environ[k] for k in ("PATH","SystemRoot","ComSpec","PATHEXT","SystemDrive","WINDIR","NUMBER_OF_PROCESSORS","PROCESSOR_ARCHITECTURE") if k in os.environ}
env.update(HOME=str(root),USERPROFILE=str(root),TMPDIR=str(root),TEMP=str(root),TMP=str(root),
           APPDATA=str(root/"roaming"),LOCALAPPDATA=str(root/"local"),
           OPENCLAW_STATE_DIR=str(state),OPENCLAW_CONFIG_PATH=str(cfg),OPENCLAW_NO_RESPAWN="1",
           OPENCLAW_TEST_DISABLE_UPDATE_CHECK="1",OPENCLAW_DISABLE_BONJOUR="1",NO_COLOR="1")
stage = "init"
gw = None
on = None
def require(ok):
    if not ok:
        raise RuntimeError(stage)
def ready():
    c = http.client.HTTPConnection("127.0.0.1", port, timeout=3)
    try:
        c.request("GET","/readyz")
        r = c.getresponse()
        return r.status == 200 and json.loads(r.read()).get("ready") is True
    except Exception:
        return False
    finally:
        c.close()
def revision():
    js = """
import { GatewayClient } from './src/gateway/client.ts';
const c = new GatewayClient({
  url:'ws://127.0.0.1:46200', token:'dummy-230620-loopback-only-not-a-real-key',
  clientName:'cli', mode:'cli', scopes:['operator.read'],
  onConnectError:()=>process.exit(2),
  onHelloOk: async () => {
    try {
      const {configRevisionHash, appliedConfigHash} = await c.request('config.get',{});
      console.log(JSON.stringify({configRevisionHash, appliedConfigHash}));
      c.stop();
    } catch { process.exit(3); }
  }
});
c.start();
"""
    p = sp.run(cli[:-1]+["--input-type=module","-e",js],env=env,
               stdin=sp.DEVNULL,stdout=sp.PIPE,stderr=sp.PIPE,timeout=120)
    print("GatewayClient config.get exit",p.returncode,flush=True)
    require(p.returncode == 0)
    data = json.loads(p.stdout)
    a,b = data["configRevisionHash"],data["appliedConfigHash"]
    require(bool(a and b))
    return a,b
try:
    with socket.socket() as s:
        require(os.name=="nt")
        s.bind(("127.0.0.1",port))
    cfg.write_text(json.dumps(dict(update=dict(checkOnStart=False),discovery=dict(mdns=dict(mode="off")),
        plugins=dict(enabled=False),browser=dict(enabled=False),
        gateway=dict(mode="local",port=port,bind="custom",customBindHost="127.0.0.1",
            auth=dict(mode="token",token="dummy-230620-loopback-only-not-a-real-key"),
            controlUi=dict(enabled=False),reload=dict(mode="off")))),encoding="utf-8")
    stage = "initial readiness"
    with (root/"gw.log").open("wb") as f:
        gw = sp.Popen(cli+["gateway","run"],env=env,stdin=sp.DEVNULL,stdout=f,stderr=sp.STDOUT)
    end = time.monotonic()+180
    while not ready():
        require(gw.poll() is None and time.monotonic()<end)
        time.sleep(1)
    stage = "prewarm"
    rev,applied = revision()
    require(rev == applied and ready())
    print("before: /readyz 200 ready=true; config.get saved=applied=A; bind=custom 127.0.0.1, reload=off",flush=True)
    args = "onboard --non-interactive --accept-risk --mode local --auth-choice skip --skip-skills --skip-channels --skip-ui --skip-bootstrap --gateway-bind loopback --gateway-port 46200".split()
    print("openclaw"," ".join(args),flush=True)
    stage = "onboard"
    start = time.monotonic()
    changed = None
    samples = []
    with (root/"on.log").open("wb") as f:
        on = sp.Popen(cli+args,env=env,stdin=sp.DEVNULL,stdout=f,stderr=sp.STDOUT)
    while on.poll() is None:
        require(gw.poll() is None and time.monotonic()-start<240)
        try:
            if changed is None and json.loads(cfg.read_bytes())["gateway"]["bind"] == "loopback":
                changed = time.monotonic()
        except (OSError,ValueError,KeyError):
            pass
        if changed is not None:
            samples.append(ready())
        time.sleep(0.4)
    elapsed = time.monotonic()
    msg = "gateway reachable but saved configuration not applied yet (restart pending)"
    pending = msg in (root/"on.log").read_text(encoding="utf-8",errors="replace")
    print("onboard exit",on.returncode,"elapsed %.1fs"%(elapsed-start),"after bind write %.1fs"%(elapsed-(changed or elapsed)),flush=True)
    print("Last check:",msg if pending else "expected pending detail not found",flush=True)
    print("post-write /readyz 200 ready=true samples",sum(samples),"of",len(samples),flush=True)
    stage = "post-write"
    require(ready() and gw.poll() is None)
    now = json.loads(cfg.read_bytes())["gateway"]
    require(now["bind"]=="loopback" and now["port"]==port and now["reload"]["mode"]=="off")
    current,actual = revision()
    print("after: disk bind=loopback; config.get saved still A:",current==rev,"applied still A:",actual==applied,flush=True)
    require(gw.poll() is None and ready() and current!=rev and actual==applied)
    stage = "pending deadline"
    require(on.returncode==1 and pending and changed and elapsed-changed>=14 and samples and all(samples))
    print("PASS: original process alive and ready, restart-required write rejected at deadline")
except Exception:
    print("FAIL stage:",stage,flush=True)
    sys.exit(1)
finally:
    for p in (on,gw):
        if p is not None and p.poll() is None:
            p.kill()
            p.wait()
'@ | python -I -
exit $LASTEXITCODE

