# Proof for openclaw/openclaw#227554 (Finder metadata during plugin capture), GitHub-hosted macOS runner.
# Real `openclaw gateway run` from this PR head, then from its parent (only the 4 PR files swapped back), each in a
# throwaway HOME on loopback with a synthetic local plugin from plugins.load.paths. Finder itself is not available
# headless: churn.mjs rewrites <plugin>/.DS_Store in place the way Finder rewrites view metadata, and
# finder-dispose.mjs writes .DS_Store into a capture folder once its removal has started. Public fixtures only.
$ErrorActionPreference = 'Stop'
$Head = '8e848a0e9ef250b8500a3410808d34c62d4130c4'
$Base = 'd22b466a56d3e0eb8c2ec93affe913eb539646b1'
$Files = @('src/plugins/plugin-generation-artifact.streaming.test.ts','src/plugins/plugin-generation-receipt.ts','src/plugins/plugin-package-metadata-capture.ts','src/plugins/plugin-source-file.ts')
$got = (git rev-parse HEAD).Trim()
if ($got -ne $Head) { Write-Output ('head mismatch: ' + $got); exit 2 }
$Os = if (Get-Command sw_vers -ErrorAction SilentlyContinue) { 'macOS ' + (sw_vers -productVersion) + ' ' + (uname -m) } else { (uname -sr) + ' ' + (uname -m) }
Write-Output ('os: ' + $Os)
Write-Output ('node: ' + (node --version) + ' pnpm: ' + (pnpm --version))
$kit = Join-Path $env:PROOF_OUT 'kit'
New-Item -ItemType Directory -Force -Path (Join-Path $kit 'plugin') | Out-Null
Set-Content -Path (Join-Path $kit 'leg.sh') -Value @'
#!/usr/bin/env bash
# usage: leg.sh <worktree> <port> <rundir> <churn: none|meta|payload> <name>
# Starts a throwaway Gateway on <rundir> state (kept across legs = restart), with the churner
# running for the whole startup, waits for ready or exit, prints a one-line verdict, stops it.
set -u
WT=$1; PORT=$2; RUN=$3; MODE=$4; NAME=$5; KIT=$(cd "$(dirname "$0")" && pwd)
umask 077
mkdir -p "$RUN/hm" "$RUN/state" "$RUN/tmp"
if [ ! -d "$RUN/plugin" ]; then
  cp -R "$KIT/plugin" "$RUN/plugin"
  mkdir -p "$RUN/plugin/assets"; node -e 'const fs=require("fs");for(let i=0;i<3000;i++)fs.writeFileSync(process.argv[1]+"/a"+String(i).padStart(4,"0")+".txt","asset "+i+"\n")' "$RUN/plugin/assets"
  printf '{ "gateway": { "port": %s, "bind": "loopback", "mode": "local" },\n  "plugins": { "load": { "paths": ["%s"] }, "entries": { "dsstore-probe": { "enabled": true } } } }\n' "$PORT" "$RUN/plugin" > "$RUN/openclaw.json"
fi
cp "$KIT/plugin/payload.js" "$RUN/plugin/payload.js"
LOG="$RUN/$NAME.log"; STOP="$RUN/$NAME.stop"; rm -f "$STOP"
CH=""
case $MODE in
  static) printf 'Finder view metadata\n' > "$RUN/plugin/.DS_Store";;
  meta) node "$KIT/churn.mjs" "$RUN/plugin/.DS_Store" "$STOP" meta > "$RUN/$NAME.churn" 2>&1 & CH=$!;;
  payload) node "$KIT/churn.mjs" "$RUN/plugin/payload.js" "$STOP" payload > "$RUN/$NAME.churn" 2>&1 & CH=$!;;
  dispose) mkdir -p "$RUN/state/tmp/plugin-captures"
           node "$KIT/churn.mjs" "$RUN/plugin/payload.js" "$STOP" payload > "$RUN/$NAME.churn" 2>&1 & CH=$!
           node "$KIT/finder-dispose.mjs" "$RUN/state/tmp/plugin-captures" "$STOP" "${FINDER_MAX:-1}" > "$RUN/$NAME.finder" 2>&1 & FD=$!;;
esac
sleep 0.3
TRACE=(); [ -n "${STRACE:-}" ] && TRACE=(strace -f -qq -e trace=rmdir,unlinkat -e signal=none -o "$RUN/$NAME.strace")
${TRACE[@]+"${TRACE[@]}"} env -i PATH="$PATH" HOME="$RUN/hm" OPENCLAW_STATE_DIR="$RUN/state" OPENCLAW_CONFIG_PATH="$RUN/openclaw.json" TMPDIR="$RUN/tmp" OPENCLAW_VITEST_RUNTIME=node NO_COLOR=1 \
  node "$WT/openclaw.mjs" gateway run --port "$PORT" --bind loopback --allow-unconfigured --auth none > "$LOG" 2>&1 &
GW=$!
st=timeout
for i in $(seq 1 120); do
  if grep -q '\[gateway\] ready' "$LOG"; then st=ready; break; fi
  if ! kill -0 $GW 2>/dev/null; then st=exited; break; fi
  sleep 0.5
done
sleep 2
leftover=$(find "$RUN/state/tmp/plugin-captures" -maxdepth 6 -type d -name 'openclaw-plugin-build-*' 2>/dev/null | wc -l)
enot=$(grep -c ENOTEMPTY "$LOG")
caps=$(find "$RUN/state/tmp/plugin-captures" -name .DS_Store 2>/dev/null | wc -l | tr -d ' ')
pcopy=$(find "$RUN/state/tmp/plugin-captures" -path '*node_modules/plugin/payload.js' 2>/dev/null | wc -l | tr -d ' ')
touch "$STOP"; [ -n "$CH" ] && wait $CH; [ -n "${FD:-}" ] && wait $FD
# Stop the Gateway itself (the port owner), not a wrapper such as strace.
GWPID=$( (ss -ltnpH "sport = :$PORT" 2>/dev/null || true) | grep -o 'pid=[0-9]*' | head -1 | cut -d= -f2)
[ -z "$GWPID" ] && command -v lsof >/dev/null && GWPID=$(lsof -nP -t -iTCP:"$PORT" -sTCP:LISTEN 2>/dev/null | head -1)
kill -TERM ${GWPID:-$GW} 2>/dev/null; for i in $(seq 1 40); do kill -0 $GW 2>/dev/null || break; sleep 0.5; done
kill -0 $GW 2>/dev/null && { kill -KILL $GW; st="$st+killed"; }
wait $GW 2>/dev/null; rc=$?
reg=$(grep -c 'dsstore-probe registered' "$LOG")
rej=$(grep -E -o 'Plugin source changed[^"]{0,160}' "$LOG" | head -1 | sed "s#$RUN#<run>#g")
lf=$(grep -E -o 'failed to load plugin[^"]{0,80}|dsstore-probe[^"]{0,40}(failed|error)[^"]{0,80}' "$LOG" | head -1 | sed "s#$RUN#<run>#g")
echo "LEG $NAME churn=$MODE finder_max=${FINDER_MAX:-1} enotempty_log_lines=$enot build_dirs_while_running=$leftover $(cat "$RUN/$NAME.finder" 2>/dev/null) gateway=$st exit=$rc registered=$reg ds_store_in_captures=$caps payload_in_captures=$pcopy $(cat "$RUN/$NAME.churn" 2>/dev/null) | reject: ${rej:-none} | loadfail: ${lf:-none}"
'@
Set-Content -Path (Join-Path $kit 'churn.mjs') -Value @'
// usage: node churn.mjs <file> <stopfile> <meta|payload>
// meta:    rewrites <file> in place (truncate + write, like Finder rewriting view metadata),
//          alternating 64 B and 48 KiB bodies.
// payload: modifies a selected plugin module in place without ever making it invalid JS:
//          grows it by a trailing 48 KiB comment, then truncates back to the original module.
// Runs until <stopfile> exists, then prints the write count.
import fs from "node:fs";
const [file, stop, mode] = process.argv.slice(2);
let n = 0;
let step;
if (mode === "payload") {
  const base = fs.readFileSync(file);
  const grown = Buffer.concat([base, Buffer.from(`//${"x".repeat(48 * 1024)}\n`)]);
  const fd = fs.openSync(file, "r+");
  step = () => { if (n++ % 2 === 0) fs.writeSync(fd, grown, 0, grown.length, 0); else fs.ftruncateSync(fd, base.length); };
} else {
  const bodies = [Buffer.alloc(64, 0x61), Buffer.alloc(48 * 1024, 0x62)];
  step = () => fs.writeFileSync(file, bodies[n++ % 2]);
}
const tick = () => {
  if (fs.existsSync(stop)) { console.log(`churn ${mode} writes=${n}`); return; }
  for (let i = 0; i < 20; i++) step();
  setImmediate(tick);
};
tick();
'@
Set-Content -Path (Join-Path $kit 'finder-dispose.mjs') -Value @'
// usage: node finder-dispose.mjs <plugin-captures dir> <stopfile> [maxPerDir=1 | tMS]
// tMS (control): keep recreating <dir>/.DS_Store whenever it is missing for MS milliseconds.
// Acts like Finder writing view metadata into a folder while it is being deleted:
// for each capture directory openclaw-plugin-build-*, once a file under its assets/ has been
// seen and then disappears (removal traversal has started) while the directory still exists,
// writes <dir>/.DS_Store, at most maxPerDir times per directory. Prints what it did.
import fs from "node:fs";
import path from "node:path";
const [root, stop, maxArg = "1"] = process.argv.slice(2);
const timed = maxArg.startsWith("t");
const max = timed ? Infinity : Number(maxArg);
const windowMs = timed ? Number(maxArg.slice(1)) : 0;
const seen = new Map(); // dir -> {sentinel, injected}
let injected = 0, dirs = 0;
const find = (d, depth) => {
  let entries; try { entries = fs.readdirSync(d, { withFileTypes: true }); } catch { return; }
  for (const e of entries) {
    if (!e.isDirectory()) continue;
    const p = path.join(d, e.name);
    if (e.name.startsWith("openclaw-plugin-build-")) { if (!seen.has(p)) { seen.set(p, { sentinel: null, n: 0 }); dirs++; } }
    else if (depth < 4) find(p, depth + 1);
  }
};
const sentinelOf = (d) => {
  const a = path.join(d, "package-0", "node_modules", "plugin", "assets", "a0000.txt");
  return fs.existsSync(a) ? a : null;
};
const tick = () => {
  if (fs.existsSync(stop)) { console.log(`finder-dispose capture_dirs=${dirs} injected=${injected}`); return; }
  find(root, 0);
  for (const [d, s] of seen) {
    if (!s.sentinel) { s.sentinel = sentinelOf(d); continue; }
    const meta = path.join(d, ".DS_Store");
    if (s.n < max && !fs.existsSync(s.sentinel) && fs.existsSync(d) && !(timed && s.n > 0 && fs.existsSync(meta))) {
      if (timed && s.first && Date.now() - s.first > windowMs) continue;
      try { fs.writeFileSync(meta, Buffer.alloc(64, 0x61)); s.n++; injected++; s.first ??= Date.now(); } catch {}
    }
  }
  setImmediate(tick);
};
tick();
'@
Set-Content -Path (Join-Path $kit 'plugin/package.json') -Value @'
{
  "name": "dsstore-probe",
  "version": "1.0.0",
  "type": "module",
  "openclaw": { "extensions": ["./index.js"] }
}
'@
Set-Content -Path (Join-Path $kit 'plugin/openclaw.plugin.json') -Value @'
{
  "id": "dsstore-probe",
  "name": "DS_Store probe",
  "description": "Proof fixture: loads one payload module",
  "activation": { "onStartup": true },
  "configSchema": { "type": "object", "additionalProperties": false }
}
'@
Set-Content -Path (Join-Path $kit 'plugin/index.js') -Value @'
import { payload } from "./payload.js";
export default {
  id: "dsstore-probe",
  name: "DS_Store probe",
  register(api) {
    api.logger.info(`dsstore-probe registered payload=${payload}`);
  },
};
'@
Set-Content -Path (Join-Path $kit 'plugin/payload.js') -Value @'
export const payload = "payload-v1";
'@
chmod +x (Join-Path $kit 'leg.sh')
$ErrorActionPreference = 'Continue'
$env:OPENCLAW_BUILD_WORKER_DEPLOY_BUNDLE = '0'
# The runner has ~7 GB RAM; the default tsdown heap (12 GB) thrashed run 1 past the 30-minute step limit.
$env:OPENCLAW_TSDOWN_MAX_OLD_SPACE_MB = '4096'
$Clock = [System.Diagnostics.Stopwatch]::StartNew()
# Runtime-only build (the Docker image's build: no declarations, no Control UI bundle), with a watchdog.
function Build([string]$name, [string]$log, [int]$limitMin) {
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  $out = Join-Path $env:PROOF_OUT $log
  $p = Start-Process -FilePath 'pnpm' -ArgumentList 'build:docker' -RedirectStandardOutput $out -RedirectStandardError ($out + '.err') -NoNewWindow -PassThru
  while (-not $p.WaitForExit(120000)) {
    $last = (Get-Content $out -Tail 1 -ErrorAction SilentlyContinue)
    if ($last) { $last = $last.Substring(0, [Math]::Min(100, $last.Length)) }
    Write-Output ('  ' + $name + ' running ' + [int]$sw.Elapsed.TotalMinutes + ' min; last: ' + $last)
    if ($sw.Elapsed.TotalMinutes -ge $limitMin) {
      Write-Output ($name + ' TIMEOUT after ' + $limitMin + ' min; log tail:')
      Get-Content $out -Tail 15; Get-Content ($out + '.err') -Tail 5
      exit 3
    }
  }
  $p.WaitForExit()
  Write-Output ($name + ' exit=' + $p.ExitCode + ' seconds=' + [int]$sw.Elapsed.TotalSeconds)
  if ($p.ExitCode -ne 0) { Get-Content $out -Tail 15; Get-Content ($out + '.err') -Tail 5; exit $p.ExitCode }
}
function Step([string]$name, [string]$log, [scriptblock]$body) {
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  & $body *> (Join-Path $env:PROOF_OUT $log)
  $rc = $LASTEXITCODE
  Write-Output ($name + ' exit=' + $rc + ' seconds=' + [int]$sw.Elapsed.TotalSeconds)
  if ($rc -ne 0) { Get-Content (Join-Path $env:PROOF_OUT $log) -Tail 20; exit $rc }
}
$Port = '55541'
$legs = New-Object System.Collections.Generic.List[string]
function Legs([string]$side) {
  $src = (Get-Location).Path
  $leg = Join-Path $kit 'leg.sh'
  # Short, symlink-free run root: macOS caps Unix socket paths at 104 bytes and /tmp is a symlink there.
  $r = (bash -c 'cd /tmp && pwd -P').Trim() + '/p227554-' + $side; New-Item -ItemType Directory -Force -Path $r | Out-Null; chmod 700 $r
  $plan = @(
    @{ dir = 'static'; mode = 'static'; name = 'static' },
    @{ dir = 'main'; mode = 'meta'; name = 'start' },
    @{ dir = 'main'; mode = 'meta'; name = 'restart' },
    @{ dir = 'main'; mode = 'payload'; name = 'payload' },
    @{ dir = 'main'; mode = 'none'; name = 'quiet' },
    @{ dir = 'd1'; mode = 'dispose'; name = 'dispose1' },
    @{ dir = 'd2'; mode = 'dispose'; name = 'dispose2' }
  )
  foreach ($p in $plan) {
    $run = Join-Path $r $p.dir
    New-Item -ItemType Directory -Force -Path $run | Out-Null
    $line = (bash $leg $src $Port $run $p.mode $p.name 2>$null | Select-String -Pattern '^LEG ' | Select-Object -Last 1)
    $txt = if ($line) { $line.Line } else { 'LEG ' + $p.name + ' no verdict' }
    $txt = $side + ' ' + ($txt -replace '^LEG ', '')
    Write-Output $txt
    $legs.Add($txt)
  }
}
Step 'pnpm install' 'install.log' { pnpm install --frozen-lockfile --ignore-scripts }
Build 'pnpm build:docker (head)' 'build-head.log' 14
Legs 'head'
if ($Clock.Elapsed.TotalMinutes -gt 13) {
  Write-Output ('base side skipped: ' + [int]$Clock.Elapsed.TotalMinutes + ' min used, not enough left for a second build')
} else {
git fetch -q --no-tags --depth 1 origin $Base
git checkout FETCH_HEAD -- $Files
Write-Output ('base files from ' + (git rev-parse FETCH_HEAD).Trim().Substring(0,12) + ': ' + ((git diff --name-only $Head -- $Files | Measure-Object).Count) + ' of 4 differ from head')
Build 'pnpm build:docker (base)' 'build-base.log' ([int](27 - $Clock.Elapsed.TotalMinutes - 4))
Legs 'base'
git checkout $Head -- $Files
}
Write-Output ''
Write-Output 'SUMMARY (fields per leg: side name churn ... gateway= registered= ds_store_in_captures= | reject | loadfail)'
Write-Output ($Os + ', ' + [int]$Clock.Elapsed.TotalMinutes + ' min, node ' + (node --version) + ', head ' + $Head.Substring(0,12) + ', base ' + $Base.Substring(0,12))
foreach ($l in $legs) {
  $s = $l -replace 'enotempty_log_lines', 'enotempty' -replace 'build_dirs_while_running', 'builddirs' -replace 'finder-dispose capture_dirs=\d+ ', '' -replace 'churn (meta|payload) writes=\d+ ', '' -replace ' +', ' '
  if ($s.Length -gt 250) { $s = $s.Substring(0, 250) }
  Write-Output ('  ' + $s)
}
exit 0
