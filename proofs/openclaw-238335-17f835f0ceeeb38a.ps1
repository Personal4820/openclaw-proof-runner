# GitHub-hosted macOS only. CLI from source, one bash session, one dormant LaunchAgent.
$ErrorActionPreference = 'Stop'
if (-not $IsMacOS -or $env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_OS -ne 'macOS' -or $env:GITHUB_WORKFLOW -ne 'proof') { exit 2 }
@'
import os, sys, subprocess as sp, plistlib, tempfile, shutil, json, re, platform, stat, time, socket
from pathlib import Path
head = '9ba3b11880a48a3a61149a74944cade2dcc485b3'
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

def cli(command):
    require(command in ['openclaw --profile default doctor --non-interactive','openclaw --profile default doctor --fix'])
    print('$ ' + command, flush=True)
    output = root/'output'
    shell.stdin.write(command+' </dev/null >"$TMPDIR/output" 2>&1\n' + 'echo "$? $OPENCLAW_PROFILE"\n')
    shell.stdin.flush()
    result = shell.stdout.readline().strip().split()
    require(len(result)==2 and result[0].isdigit() and result[1]=='work')
    print('exit='+result[0]+'; shell OPENCLAW_PROFILE='+result[1])
    data = re.sub(r'\x1b\[[0-9;?]*[a-zA-Z]', '', output.read_text(errors='replace'))
    if result[0]!='0':
        for msg in ['Cannot find module','Cannot find package','Invalid config','unknown option','ERR_MODULE_NOT_FOUND','Permission denied','not supported','SyntaxError','TypeError','Error:']:
            if msg in data:
                print('diagnostic category: '+msg)
        sys.exit(int(result[0]))
    return data

def inspect(rev):
    global stage
    stage = 'checkout '+rev
    git('checkout','--quiet','--detach',rev)
    require(git('rev-parse','HEAD')==rev and not git('diff','--name-only','HEAD','--','src'))
    print(rev)
    stage = 'Doctor '+rev
    data = cli('openclaw --profile default doctor --non-interactive')
    title = 'Foreign launchd jobs (macOS)'
    if title not in data or label not in data:
        print('INCONCLUSIVE: note present='+str(title in data)+' fixture present='+str(label in data))
        return None
    # Keep all text in the note; remove terminal borders, line wraps and disposable program path.
    start = data.index(title)
    section = data[start:start+1400]
    flat = ' '.join(re.sub(r'[│┃╎╏┆┊|]', ' ', section).split())
    end = 'to remove confirmed stray Gateway lifecycle jobs.'
    if end not in flat:
        print('No complete summary; removable='+str('Removable with' in flat)+' lifecycle restart='+str('lifecycle=restart' in flat))
        return None
    note = flat[len(title):flat.index(end)+len(end)]
    note = note[note.index(label):].replace(str(program),'<fixture>/openclaw')
    job, sep, summary = note.partition(' Run ')
    require(sep and re.fullmatch(re.escape(label)+r': program=<fixture>/openclaw, keepalive=false, Gateway lifecycle=restart Removable with openclaw (?:--profile default )?doctor --fix\.',job))
    require(re.fullmatch(r'openclaw (?:--profile default )?doctor --fix',summary))
    print(title+'\n'+job.replace(' Removable','\n  Removable')+'\nRun '+summary+' '+end)
    require(listed()=={label} and ctl('print',target).returncode==0)
    return summary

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
    require('parent ec333d5b0d66fe7c02ece6b4c3a9ce259874ac28' in git('cat-file','-p',head).splitlines())
    stage = 'dependencies'
    require(run('pnpm','--version').stdout.strip()=='12.15.0')
    install = run('pnpm','install','--frozen-lockfile','--ignore-scripts',timeout=850)
    print('pnpm 12.15.0 frozen install exit='+str(install.returncode),flush=True)
    if install.returncode:
        sys.exit(install.returncode)
    stage = 'protocol validators'
    gen = run('pnpm','protocol:validators:prepare',timeout=300)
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
        hint = inspect(head)
        if hint!='openclaw --profile default doctor --fix':
            print('STOP: no explicit default summary to replay')
            return
        stage = 'follow summary'
        require(listed()=={label})
        print('<work-state> unchanged after inspections='+str(snap(work)==before))
        prework = snap(work)
        config = default/'openclaw.json'
        config.chmod(0o644)
        pre = snap(default)
        print('<default-state>/openclaw.json mode before='+mode(config))
        result = cli(hint)
        print('<default-state>/openclaw.json mode after='+mode(config)+'; default tree changed='+str(pre!=snap(default)))
        print('<work-state> contents, modes and mtimes unchanged='+str(before==snap(work)))
        print('<work-state> unchanged by fix='+str(prework==snap(work)))
        for msg in ['Removed stray launchd job '+label, 'Disabled at login; plist retained.', 'Foreign launchd job repair skipped','Removal not confirmed for launchd job '+label]:
            if msg in result:
                print(msg)
        after = ctl('print',target)
        print('launchctl print exit='+str(after.returncode)+' service not found='+str('could not find service' in after.stdout.lower())+' listed='+str(label in listed())+' plist retained='+str(plist.exists()))
        print('base bare='+str(old=='openclaw doctor --fix')+' head explicit default=True')
    finally:
        shell.stdin.close()
        shell.wait(timeout=20)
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
except Exception as e:
    print('STOP: '+stage+' '+type(e).__name__)
    sys.exit(1)
'@ | python3 -I -
exit $LASTEXITCODE
