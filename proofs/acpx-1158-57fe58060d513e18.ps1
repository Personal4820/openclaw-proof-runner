# openclaw/acpx 1158: built CLI, four synthetic directories on Windows.
$ErrorActionPreference = 'Stop'
$headSha = '115304bbf40780d1cec30cc6a77b0264669cb677'
$baseSha = 'efc2088abc49b0cb4fb867b4df9707b5ce90f72e'
if (-not $IsWindows) { throw 'requires Windows' }
$initial = git rev-parse HEAD
if ($LASTEXITCODE -ne 0 -or $initial -ne $headSha) { throw 'unexpected head' }
$version = pnpm --version
if ($LASTEXITCODE -ne 0 -or $version -ne '11.28.12') { throw 'unexpected pnpm' }
Write-Output "Windows $([Environment]::OSVersion.Version) pnpm=$version"
git fetch --no-tags --depth 1 -q origin $baseSha
if ($LASTEXITCODE -ne 0) { throw 'base fetch failed' }
pnpm install --frozen-lockfile --ignore-scripts --reporter=silent
if ($LASTEXITCODE -ne 0) { throw 'install failed' }
$probe = @'
const {spawnSync} = require('node:child_process');
const {mkdirSync, mkdtempSync} = require('node:fs');
const {join, resolve} = require('node:path');
const {tmpdir} = require('node:os');
const cli = resolve('dist/cli.js');
const root = mkdtempSync(join(tmpdir(), 'acpx proof '));
const stage = process.argv[2];
console.log(stage, process.platform, process.version);
let passed = 0;
for (const [key, label, rel, args] of [
  ['global','Config file','.acpx/config.json',['config','show']],
  ['project','Config file','.acpxrc.json',['config','show']],
  ['mcp','MCP config file','mcp dir',['--mcp-config','mcp dir','config','show']],
  ['archive','Session archive','archive dir',['sessions','import','archive dir']]
]) {
  const home = join(root,key,'home');
  const cwd = join(root,key,'work');
  const dir = join(key === 'global' ? home : cwd,rel);
  for (const d of [home,cwd,dir]) mkdirSync(d,{recursive:true});
  const r = spawnSync(process.execPath,[cli,'--format','json',...args],{
    cwd, encoding:'utf8',timeout:30000,
    env:{SystemRoot:process.env.SystemRoot,USERPROFILE:home,HOME:home,TEMP:root,TMP:root}
  });
  if (r.error) throw new Error('CLI launch failed: '+key);
  const response = [r.stdout,r.stderr].flatMap(stream=>stream.split(/\r?\n/))
    .map(line=>{try{return JSON.parse(line)}catch{return null}})
    .filter(v=>v?.jsonrpc==='2.0' && v.error);
  if (response.length !== 1) throw new Error('expected one JSON error: '+key);
  const {code,message,data} = response[0].error;
  const expected = label+' is not a file: '+(key === 'archive' ? rel : dir);
  const bare = message === 'EISDIR: illegal operation on a directory, read';
  const exact = message === expected;
  const diagnostic = bare ? 'bare EISDIR' : exact ? label+' is not a file: '+(key==='archive'?rel:'<absolute>/'+rel) : 'other';
  console.log(key,diagnostic,'exit='+r.status,'rpc='+code,'runtime='+(data?.acpxCode==='RUNTIME'));
  if (r.status === 1 && code === -32603 && data?.acpxCode === 'RUNTIME' &&
      (stage === 'before' ? bare : exact)) passed++;
}
console.log(stage,passed+'/4 matched');
if (passed !== 4) process.exitCode = 1;
'@
$failed = 0
foreach ($sha in @($baseSha,$headSha)) {
  git checkout -q --detach $sha
  if ($LASTEXITCODE -ne 0) { throw 'checkout failed' }
  $got = git rev-parse HEAD
  if ($LASTEXITCODE -ne 0 -or $got -ne $sha) { throw 'unexpected revision' }
  $stage = if ($sha -eq $baseSha) { 'before' } else { 'after' }
  Write-Output "$stage $got"
  pnpm run build *> $null
  if ($LASTEXITCODE -ne 0) { throw 'build failed' }
  $probe | node - $stage
  if ($LASTEXITCODE -ne 0) { $failed = 1 }
}
exit $failed
