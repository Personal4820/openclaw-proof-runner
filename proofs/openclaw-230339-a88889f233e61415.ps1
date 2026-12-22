# openclaw/openclaw#230339: two separate disposable work-profile LaunchAgents.
$ErrorActionPreference = 'Stop'
if (-not $IsMacOS -or $env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_OS -ne 'macOS' -or $env:GITHUB_WORKFLOW -ne 'proof') { exit 2 }
@'
import json, os, platform, plistlib, shlex, shutil, socket, stat, subprocess, sys, tempfile, time
from pathlib import Path

head = '8f02d6fe35fc62957becb8a3c3197b688a3ee348'
stage = 'preflight'
domain = 'gui/' + str(os.getuid())
port = 43390
source = Path.cwd().resolve()
node = shutil.which('node')
os.umask(0o077)

def check(ok):
    if not ok:
        raise RuntimeError()

def run(args, env=None, timeout=120):
    return subprocess.run(args, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, timeout=timeout, text=True, errors='replace')

def ctl(verb, target):
    return run(['/bin/launchctl', verb, target], timeout=20)

def missing(result):
    return result.returncode != 0 and 'could not find service' in result.stdout.lower()

def available():
    with socket.socket() as s:
        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        s.bind(('127.0.0.1', port))

def cli(env, args):
    print('openclaw --profile work ' + ' '.join(args), flush=True)
    result = run([node, '--import', './scripts/tsx.mjs', 'src/entry.ts', '--profile', 'work', *args], env)
    print('exit=' + str(result.returncode), flush=True)
    if result.returncode:
        for marker in ['Invalid config','not loaded','not installed','bootstrap failed','not permitted',
                       'not be verified','not found','not supported','refusing','unknown option',
                       'timed out','Cannot find module','Cannot find package','failed to start']:
            if marker.lower() in result.stdout.lower():
                print('diagnostic category: ' + marker)
        sys.exit(result.returncode)
    return result.stdout.splitlines()

def test(kind, label):
    global stage
    stage = kind + ' isolation'
    target = domain + '/' + label
    check(missing(ctl('print', target)) and missing(ctl('print', 'system/' + label)))
    available()
    root = Path(tempfile.mkdtemp(dir=os.environ['RUNNER_TEMP'])).resolve()
    home, tmp = root/'home', root/'tmp'
    state, workspace = home/'.openclaw-work', home/'workspace'
    for path in [home, tmp, state, workspace]:
        path.mkdir(mode=0o700)
    (workspace/'sample').write_text('fixture')
    config = state/'openclaw.json'
    config.write_text(json.dumps({
        'gateway': {'mode':'local','bind':'loopback','port':port,'auth':{'mode':'none'}},
        'update': {'checkOnStart':False},
        'agents': {'defaults':{'workspace':str(workspace)}},
        'discovery': {'mdns':{'mode':'off'}},
        'plugins': {'enabled':False}
    }))
    wrapper = home/'openclaw'
    wrapper.write_text('#!/bin/sh\ncd ' + shlex.quote(str(source)) + ' || exit 1\nexec ' +
                       shlex.quote(node) + ' --import ./scripts/tsx.mjs src/entry.ts "$@"\n')
    wrapper.chmod(0o700)
    env = dict(HOME=str(home), TMPDIR=str(tmp), OPENCLAW_STATE_DIR=str(state),
               OPENCLAW_CONFIG_PATH=str(config), OPENCLAW_WRAPPER=str(wrapper), NO_COLOR='1',
               PATH=str(Path(node).parent)+':/usr/bin:/bin:/usr/sbin:/sbin')
    plist = home/'Library'/'LaunchAgents'/(label+'.plist')
    log = home/'Library'/'Logs'/'openclaw'/(kind+'-work.log')
    check(not plist.exists() and not log.exists())
    install = [kind, 'install'] + (['--host','127.0.0.1'] if kind == 'node' else []) + ['--port',str(port)]
    uninstall = ['node','uninstall'] if kind == 'node' else [
        'uninstall','--service','--state','--workspace','--yes','--non-interactive']
    try:
        stage = kind + ' install'
        cli(env, install)
        stage = kind + ' plist ownership'
        check(plist.resolve() == plist and plist.is_file())
        data = plistlib.loads(plist.read_bytes())
        check(data['Label'] == label and data['StandardOutPath'] == str(log))
        check(str(wrapper) in data['ProgramArguments'])
        stage = kind + ' launchctl and original log'
        for _ in range(30):
            before = ctl('print', target)
            if before.returncode == 0 and str(plist) in before.stdout and log.is_file():
                break
            time.sleep(1)
        else:
            raise RuntimeError()
        check(log.resolve() == log and stat.S_ISREG(log.lstat().st_mode))
        original = log.stat()
        print(label + ': launchctl print=0; task plist loaded; StandardOutPath file present')
        stage = kind + ' uninstall'
        lines = cli(env, uninstall)
        stage = kind + ' removal'
        after = ctl('print', target)
        check(missing(after) and not os.path.lexists(plist))
        print(label + ': launchctl print=' + str(after.returncode) + ' (service not found); plist absent')
        stage = kind + ' notice'
        notice = 'Service log is not removed: ' + str(log)
        check(lines.count(notice) == 1)
        print(lines[lines.index(notice)].replace(str(home), '<HOME>'))
        stage = kind + ' retained file'
        check(log.resolve() == log and log.is_file() and os.path.samestat(original, log.lstat()))
        print(kind + ': same regular file (device and inode) retained')
        if kind == 'gateway':
            stage = 'state and workspace'
            check(not config.exists() and not (workspace/'sample').exists())
            print('config and workspace fixture removed')
    finally:
        remaining = ctl('print', target)
        if not missing(remaining):
            check(remaining.returncode == 0 and str(plist) in remaining.stdout)
            check(ctl('bootout', target).returncode == 0)
            check(missing(ctl('print', target)))

try:
    check(platform.system() == 'Darwin' and os.getuid() != 0 and node)
    check(os.environ.get('UPSTREAM_REPO') == 'openclaw/openclaw')
    check(subprocess.check_output(['git','rev-parse','HEAD'],text=True).strip() == head)
    check(subprocess.run(['/bin/launchctl','print',domain], stdout=subprocess.DEVNULL,
                         stderr=subprocess.DEVNULL, timeout=20).returncode == 0)
    print('macOS ' + platform.mac_ver()[0] + ' ' + platform.machine() + ' ' + head, flush=True)
    stage = 'dependencies'
    check(run(['pnpm','--version']).stdout.strip() == '12.15.0')
    result = run(['pnpm','install','--frozen-lockfile','--ignore-scripts'], timeout=720)
    print('pnpm 12.15.0 frozen install exit=' + str(result.returncode),flush=True)
    if result.returncode:
        sys.exit(result.returncode)
    test('gateway', 'ai.openclaw.work')
    test('node', 'ai.openclaw.node.work')
    print('PASS 2/2 launchd uninstall checks')
except Exception as error:
    print('STOP: ' + stage + ' (' + type(error).__name__ + ')')
    sys.exit(1)
'@ | python3 -I -
exit $LASTEXITCODE
