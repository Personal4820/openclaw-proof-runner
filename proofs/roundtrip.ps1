$ErrorActionPreference = 'Stop'
$actual = git rev-parse HEAD
if ($LASTEXITCODE -or $actual -ne $env:UPSTREAM_REF) { throw 'Wrong checkout' }
Write-Output "checkout $actual"
$expected = @{ Windows = 'win32'; macOS = 'darwin'; Linux = 'linux' }[$env:RUNNER_OS]
if (-not $expected) { throw "Unknown RUNNER_OS: $env:RUNNER_OS" }
$env:EXPECTED_PLATFORM = $expected
node -e "const assert=require('node:assert/strict');assert.equal(process.platform,process.env.EXPECTED_PLATFORM);assert.equal(require('./package.json').name,'openclaw');console.log('2 checks passed: platform='+process.platform+' package=openclaw',process.version)"
exit $LASTEXITCODE
