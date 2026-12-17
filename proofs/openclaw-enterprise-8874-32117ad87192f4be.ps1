# Proof for openclaw/openclaw-enterprise#8874: direct-start entry guards on native Windows.
# Arms: PR head (the checked-out source) and its merge base, fetched at depth 1.
# Each script is started directly with no arguments and no GitHub run context.
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$Head = '7de281d03480a99b0288af871a13a27a8a82ac3f'
$Base = '351246b6be10fa81ce6756f90dc93733d1a26265'
$Src = (Get-Location).Path
$BaseDir = Join-Path (Split-Path $Src -Parent) 'base'

$got = (git rev-parse HEAD).Trim()
if ($got -ne $Head) { Write-Output ('head mismatch: ' + $got); exit 2 }
git fetch -q --no-tags --depth 1 origin $Base
if ($LASTEXITCODE -ne 0) { Write-Output ('base fetch failed rc=' + $LASTEXITCODE); exit 2 }
git worktree add -q --detach $BaseDir $Base
if ($LASTEXITCODE -ne 0) { Write-Output ('base worktree failed rc=' + $LASTEXITCODE); exit 2 }
$gotBase = (git -C $BaseDir rev-parse HEAD).Trim()
if ($gotBase -ne $Base) { Write-Output ('base mismatch: ' + $gotBase); exit 2 }

$osText = [System.Environment]::OSVersion.VersionString
$nodeText = (node --version)
$guardPat = 'if .import.meta'
$headGuard = (Select-String -Path (Join-Path $Src 'scripts/ci/prepare.ts') -Pattern $guardPat | Select-Object -First 1).Line
$baseGuard = (Select-String -Path (Join-Path $BaseDir 'scripts/ci/prepare.ts') -Pattern $guardPat | Select-Object -First 1).Line
Write-Output ('os: ' + $osText)
Write-Output ('node: ' + $nodeText)
Write-Output ('head: ' + $Head)
Write-Output ('base: ' + $Base)
Write-Output ('head guard: ' + $headGuard)
Write-Output ('base guard: ' + $baseGuard)

# No GitHub run context for the scripts under test (the PR test also passes only PATH).
Get-ChildItem env: | Where-Object { $_.Name -like 'GITHUB_*' -or $_.Name -like 'RUNNER_*' -or $_.Name -like 'ACTIONS_*' } |
  ForEach-Object { Remove-Item -LiteralPath ('env:' + $_.Name) }
$left = @(Get-ChildItem env: | Where-Object { $_.Name -like 'GITHUB_*' }).Count
Write-Output ('GITHUB_* variables left: ' + $left)

$ErrorActionPreference = 'Continue'
$fail = 0
$tmp = Join-Path ([System.IO.Path]::GetTempPath()) 'p8874'
New-Item -ItemType Directory -Force -Path $tmp | Out-Null

function Invoke-Case($Label, $Dir, $Script, $WantRc, $WantErr) {
  $errFile = Join-Path $tmp ($Label + '.err')
  Push-Location $Dir
  $out = & node $Script 2> $errFile
  $rc = $LASTEXITCODE
  Pop-Location
  $nl = [string][char]10
  $stdout = (@($out) -join $nl).Trim()
  $stderr = (Get-Content -Raw -LiteralPath $errFile -ErrorAction SilentlyContinue)
  if ($null -eq $stderr) { $stderr = '' }
  $stderr = $stderr.Trim()
  if ($WantErr -eq '') { $ok = ($rc -eq $WantRc) -and ($stdout -eq '') -and ($stderr -eq '') }
  else { $ok = ($rc -eq $WantRc) -and $stderr.Contains($WantErr) }
  if (-not $ok) { $script:fail++ }
  $verdict = if ($ok) { 'as expected' } else { 'UNEXPECTED' }
  Write-Output ''
  Write-Output ('== ' + $Label + ' : node ' + $Script)
  Write-Output ('exit=' + $rc + ' stdout_chars=' + $stdout.Length + ' stderr_chars=' + $stderr.Length + ' -> ' + $verdict)
  if ($stdout) { $first = ($stdout -split $nl | Select-Object -First 3) -join ' / '; Write-Output ('stdout: ' + $first) }
  if ($stderr) { $first = ($stderr -split $nl | Select-Object -First 3) -join ' / '; Write-Output ('stderr: ' + $first) }
}

Invoke-Case 'base-prepare'   $BaseDir 'scripts/ci/prepare.ts'                   0 ''
Invoke-Case 'base-preflight' $BaseDir 'scripts/ci/full-integration-preflight.ts' 0 ''
Invoke-Case 'head-prepare'   $Src     'scripts/ci/prepare.ts'                   1 '--lane is required.'
Invoke-Case 'head-preflight' $Src     'scripts/ci/full-integration-preflight.ts' 1 'must run from main'

# The PR test file at head, and the same file against the base scripts.
Copy-Item -LiteralPath (Join-Path $Src 'tests/integration/full-integration-preflight.test.ts') `
  -Destination (Join-Path $BaseDir 'tests/integration/full-integration-preflight.test.ts') -Force
foreach ($arm in @(@{ n = 'head'; d = $Src; want = 0 }, @{ n = 'base'; d = $BaseDir; want = 1 })) {
  Push-Location $arm.d
  $t = & node --test --test-reporter=tap tests/integration/full-integration-preflight.test.ts 2>&1
  $rc = $LASTEXITCODE
  Pop-Location
  $ok = ($rc -eq $arm.want)
  if (-not $ok) { $fail++ }
  $verdict = if ($ok) { 'as expected' } else { 'UNEXPECTED' }
  Write-Output ''
  Write-Output ('== ' + $arm.n + '-test : node --test tests/integration/full-integration-preflight.test.ts (PR head test file)')
  Write-Output ('exit=' + $rc + ' -> ' + $verdict)
  @($t) | ForEach-Object { [string]$_ } | Where-Object { $_ -match '^\s*(not ok \d+|# (tests|pass|fail) \d+)' } |
    Select-Object -First 8 | ForEach-Object { Write-Output ('  ' + $_) }
}

Write-Output ''
Write-Output ('unexpected cases: ' + $fail)
if ($fail -ne 0) { exit 1 }
exit 0
