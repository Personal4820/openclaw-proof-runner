# GitHub-hosted macOS only. CLI from source, one bash session, one dormant LaunchAgent.
$ErrorActionPreference = 'Stop'
if (-not $IsMacOS -or $env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_OS -ne 'macOS' -or $env:GITHUB_WORKFLOW -ne 'proof') { exit 2 }
@'
import os, sys, subprocess as sp, plistlib, tempfile, shutil, json, re, platform, stat, time, socket
from pathlib import Path
head = 'b969fb521128d61db3d350707ec634fa728d073a'
base = '8006fbd67edc8101b295cf0558c01de4117448ca'
label = 'ai.openclaw.proof238335'
domain = 'gui/' + str(os.getuid())
target = domain + '/' + label
stage = 'preflight'
os.umask(0o077)

def require(ok):
    if not ok:
        raise RuntimeError(stage)

def run(*args, timeout=60):
    return sp.run(args, stdin=sp.DEVNULL, stdout=sp.PIPE, stderr=sp.STDOUT,
                  text=True, errors='replace', timeout=timeout)

def ctl(*args):
    return run('/bin/launchctl', *args, timeout=15)

def listed():
    result = ctl('list')
    require(result.returncode == 0)
    return {l.split()[-1] for l in result.stdout.splitlines() if l.split() and l.split()[-1].startswith('ai.openclaw.')}

def git(*args):
    p = run('git', *args, timeout=150)
    require(p.returncode == 0)
    return p.stdout.strip()

def mode(p):
    return oct(stat.S_IMODE(p.stat().st_mode))

def snap(p):
    return [(str(f.relative_to(p)), f.lstat().st_mtime_ns, mode(f), f.read_bytes() if f.is_file() else None)
            for f in [p]+sorted(p.rglob('*'))]

doctor = 'openclaw --profile default doctor --non-interactive'
status = 'openclaw --profile default gateway status --no-probe'
fixed = 'openclaw --profile default doctor --fix'
bare = 'openclaw doctor --fix'

def allowed(command):
    return command in (doctor,status,fixed)

exits = []
def cli(command):
    require(allowed(command))
    print('$ ' + command, flush=True)
    output = root/'output'
    shell.stdin.write(command+' </dev/null >"$TMPDIR/output" 2>&1\n' + 'echo "$? $OPENCLAW_PROFILE"\n')
    shell.stdin.flush()
    import select
    require(select.select([shell.stdout],[],[],110)[0])
    result = shell.stdout.readline().strip().split()
    require(len(result)==2 and result[0].isdigit() and result[1]=='work')
    print('exit='+result[0]+'; shell OPENCLAW_PROFILE='+result[1])
    data = re.sub(r'\x1b\[[0-9;?]*[a-zA-Z]', '', output.read_text(errors='replace'))
    exits.append(int(result[0]))
    return result[0], data

titles = {doctor:'Foreign launchd jobs (macOS)',status:'Foreign launchd jobs detected (macOS).'}
suffix = ' to remove confirmed stray Gateway lifecycle jobs.'
status_intro = 'Remove confirmed stray Gateway lifecycle jobs with '
borders = r'[│┃╎╏┆┊|╭╮─━┌┐◇◆○●]'
def flatten(text):
    return ' '.join(re.sub(borders, ' ', text).split())

def excerpt(command, data):
    title = titles[command]
    start = data.find(title)
    if start<0:
        return ''
    lines = []
    for line in data[start:start+1400].splitlines():
        lines.append(line)
        flat = flatten('\n'.join(lines))
        if (command==doctor and flat.endswith(suffix)) or (command==status and status_intro in flat and flat.endswith('--fix.')):
            break
    raw = '\n'.join(lines).replace(str(program),'<fixture>/openclaw')
    # Positive vocabulary only, independent of phrase order and parser.
    words = set((' '.join(titles.values())+' '+label+': program=<fixture>/openclaw, keepalive=false, Gateway lifecycle=restart Removable with '+fixed+'. Run '+fixed+suffix+' '+status_intro+'work').split())
    if len(raw)>1300 or not set(flatten(raw).split())<=words or re.search(r'[\x00-\x08\x0b-\x1f\x7f]',raw):
        return ''
    return raw

def parse(command,raw):
    intro = titles[command]+' '+label+': program=<fixture>/openclaw, keepalive=false, Gateway lifecycle=restart Removable with '
    flat=flatten(raw)
    if not flat.startswith(intro):
        return None
    job,sep,tail=flat[len(intro):].partition('. Run ' if command==doctor else '. '+status_intro)
    end=suffix if command==doctor else '.'
    if not sep or not tail.endswith(end):
        return None
    summary=tail[:-len(end)]
    return (job,summary) if job in (bare,fixed) and summary in (bare,fixed) else None

def inspect(rev):
    global stage
    stage = 'checkout '+rev
    git('checkout','--quiet','--detach',rev)
    require(git('rev-parse','HEAD')==rev and not git('diff','--name-only','HEAD','--','src'))
    print(rev)
    hints=[]
    for command in (doctor,status):
        stage=command+' '+rev
        code,data=cli(command)
        raw=excerpt(command,data)
        print(raw or 'INCONCLUSIVE: no allowed excerpt; title='+str(titles[command] in data)+' fixture='+str(label in data),flush=True)
        pair=parse(command,raw)
        print('expected pair='+str(pair==((fixed,fixed) if rev==head else (bare,bare))))
        hints.append(pair if code=='0' else None)
        require(listed()=={label} and ctl('print',target).returncode==0)
        print('fixture still loaded')
    return hints

def proof():
    global stage, root, shell, program
    require(platform.system()=='Darwin' and os.getuid()!=0 and git('rev-parse','HEAD')==head)
    require(os.environ.get('UPSTREAM_REPO')=='openclaw/openclaw')
    print('macOS '+platform.mac_ver()[0]+' '+platform.machine(),flush=True)
    stage = 'domain'
    gui = ctl('print', domain)
    print('launchctl print gui/<uid> exit='+str(gui.returncode),flush=True)
    if gui.returncode:
        print('INCONCLUSIVE: no usable GUI domain')
        return
    require(not listed())
    stage = 'base fetch'
    git('fetch','--quiet','--no-tags','--depth=1','origin',base)
    require('parent 9ba3b11880a48a3a61149a74944cade2dcc485b3' in git('cat-file','-p',head).splitlines())
    require(all(json.loads(git('show',rev+':package.json'))['packageManager'].split('+')[0]=='pnpm@12.15.0' for rev in (base,head)))
    stage = 'dependencies'
    require(run('pnpm','--version').stdout.strip()=='12.15.0')
    install = run('pnpm','install','--frozen-lockfile','--ignore-scripts',timeout=650)
    print('pnpm 12.15.0 frozen install exit='+str(install.returncode),flush=True)
    if install.returncode:
        sys.exit(install.returncode)
    stage = 'protocol validators'
    gen = run('pnpm','protocol:validators:prepare',timeout=180)
    print('pnpm protocol:validators:prepare exit='+str(gen.returncode),flush=True)
    if gen.returncode:
        sys.exit(gen.returncode)
    stage = 'fresh account state'
    home = Path.home().resolve()
    paths = run('node','--import','./scripts/tsx.mjs','--input-type=module','-e',
        "import {resolveProfileStateDir as dir} from './src/cli/profile-utils.ts'; for (const p of ['default','work']) console.log(dir(p, {HOME: process.env.HOME}, ()=>process.env.HOME))")
    require(paths.returncode==0)
    default, work = [Path(s) for s in paths.stdout.strip().splitlines()[-2:]]
    require(default!=work and all(p.parent==home and not os.path.lexists(p) for p in (default,work)))
    require(not list((home/'Library'/'LaunchAgents').glob('ai.openclaw.*')))
    require(not listed() and ctl('print',target).returncode!=0)
    root = Path(tempfile.mkdtemp(prefix='oc',dir='/tmp')).resolve()
    program = root/'openclaw'
    program.write_text('#!/bin/sh\nexit 0\n')
    program.chmod(0o700)
    plist = root/(label+'.plist')
    plist.write_bytes(plistlib.dumps(dict(Label=label, ProgramArguments=[str(program),'gateway','restart'],
                         RunAtLoad=False,KeepAlive=False)))
    with socket.socket() as sock:
        sock.bind(('127.0.0.1',0))
        port = sock.getsockname()[1]
    for p in (default,work):
        p.mkdir(mode=0o700)
        (p/'openclaw.json').write_text(json.dumps({'gateway':{'mode':'local','port':port,'bind':'loopback'},
           'update':{'checkOnStart':False},'plugins':{'enabled':False},'discovery':{'mdns':{'mode':'off'}}}))
    before = snap(work)
    env = dict(HOME=str(home),TMPDIR=str(root),NO_COLOR='1',TERM='dumb',
               PATH=str(Path(shutil.which('node')).parent)+':/usr/bin:/bin:/usr/sbin:/sbin')
    shell = sp.Popen(['/bin/bash','--noprofile','--norc'],env=env,stdin=sp.PIPE,stdout=sp.PIPE,stderr=sp.DEVNULL,text=True)
    shell.stdin.write('openclaw() { node --import ./scripts/tsx.mjs src/entry.ts "$@"; }\nexport OPENCLAW_PROFILE=work\n')
    print('openclaw = node --import ./scripts/tsx.mjs src/entry.ts\n$ export OPENCLAW_PROFILE=work')
    try:
        stage = 'bootstrap'
        boot = ctl('bootstrap',domain,str(plist))
        live = ctl('print',target)
        print('launchctl bootstrap='+str(boot.returncode)+' print='+str(live.returncode)+' listed='+str(label in listed()))
        if boot.returncode or live.returncode or label not in listed():
            print('INCONCLUSIVE: disposable job not discoverable')
            return
        require(str(plist) in live.stdout and listed()=={label})
        old = inspect(base)
        current = inspect(head)
        if not current[0] or current[0][1]!=fixed:
            print('STOP: no explicit default summary to replay')
            return
        hint=current[0][1]
        stage = 'follow summary'
        require(listed()=={label})
        print('<work-state> unchanged after inspections='+str(snap(work)==before))
        prework = snap(work)
        config = default/'openclaw.json'
        config.chmod(0o644)
        pre = snap(default)
        print('<default-state>/openclaw.json mode before='+mode(config))
        code,result = cli(hint)
        result=flatten(result)
        print('<default-state>/openclaw.json mode after='+mode(config)+'; default tree changed='+str(pre!=snap(default)))
        print('<work-state> contents, modes and mtimes unchanged='+str(before==snap(work)))
        print('<work-state> unchanged by fix='+str(prework==snap(work)))
        for msg in ['Removed stray launchd job '+label, 'Disabled at login; plist retained.', 'Foreign launchd job repair skipped','Removal not confirmed for launchd job '+label]:
            if msg in result:
                print(msg)
        after = ctl('print',target)
        print('launchctl print exit='+str(after.returncode)+' service not found='+str('could not find service' in after.stdout.lower())+' listed='+str(label in listed())+' plist retained='+str(plist.exists()))
        print('base bare='+str(old==[(bare,bare)]*2)+' head explicit default='+str(current==[(fixed,fixed)]*2))
    finally:
        shell.stdin.close()
        try:
            shell.wait(timeout=10)
        except sp.TimeoutExpired:
            shell.terminate()
        if boot.returncode==0:
            live=ctl('print',target)
            if live.returncode==0:
                require(str(plist) in live.stdout and ctl('bootout',target).returncode==0)
            require(ctl('print',target).returncode!=0)
            require(ctl('enable',target).returncode==0)
            print('cleanup: fixture unloaded, label enabled')
        # Account state and temporary files expire with the single-use hosted VM.
try:
    proof()
    if any(exits): sys.exit(next(x for x in exits if x))
except Exception as e:
    print('STOP: '+stage+' '+type(e).__name__)
    sys.exit(1)
'@ | python3 -I -
exit $LASTEXITCODE
