# Proof for openclaw/openclaw#227408 (run 2): native Windows watched-root deletion through an existing 8.3 alias, recovery, controls.
# Arms: PR head (checked-out source) and its parent, by swapping back only the three changed source files.
# The test drives the real fs.watch, the real directory-watch host child and observeOwnedDirectory (no mocks).
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$Head = '1b2beddc8463d8c95776904523a8a3dc1b3c6b11'
$Base = '4387308a50134bd9347c4c1e89acaa77bcfdea3c'
$Files = @('src/infra/directory-watch-host.ts', 'src/infra/directory-watch-host.worker.ts', 'src/infra/owned-directory-observation.ts')
$TestRel = 'src/infra/owned-directory-observation.native-proof.test.ts'

$got = (git rev-parse HEAD).Trim()
if ($got -ne $Head) { Write-Output ('head mismatch: ' + $got); exit 2 }
Write-Output ('os: ' + [System.Environment]::OSVersion.VersionString)
Write-Output ('node: ' + (node --version))
Write-Output ('pnpm: ' + (pnpm --version))
Write-Output ('head: ' + $Head)
Write-Output ('base: ' + $Base)
# Fixture bases: the user TEMP through its existing 8.3 alias, and the same folder by its long name.
$longBase = Join-Path $env:USERPROFILE 'AppData\Local\Temp'
New-Item -ItemType Directory -Force -Path $longBase | Out-Null
$shortBase = (New-Object -ComObject Scripting.FileSystemObject).GetFolder($longBase).ShortPath
$hasAlias = $shortBase.Contains('~') -and ($shortBase -ne $longBase)
Write-Output ('8.3 alias for the user TEMP folder available: ' + $hasAlias)
if (-not $hasAlias) { Write-Output 'no 8.3 alias on this image; stopping before install'; exit 3 }
$env:PROOF_227408_BASES = ConvertTo-Json -Compress -InputObject @(@{ name = '8.3'; base = $shortBase }, @{ name = 'long'; base = $longBase })

$sw = [System.Diagnostics.Stopwatch]::StartNew()
$ErrorActionPreference = 'Continue'
pnpm install --frozen-lockfile --prefer-offline --config.ignore-scripts=false --config.engine-strict=false --config.enable-pre-post-scripts=true --config.side-effects-cache=true *> (Join-Path $env:PROOF_OUT 'install.log')
$rcInstall = $LASTEXITCODE
Write-Output ('pnpm install exit=' + $rcInstall + ' seconds=' + [int]$sw.Elapsed.TotalSeconds)
if ($rcInstall -ne 0) { Get-Content (Join-Path $env:PROOF_OUT 'install.log') -Tail 15; exit 2 }

$ts = @'
// Native proof for openclaw/openclaw#227408: real fs.watch, real directory-watch host child,
// real observeOwnedDirectory. No mocks. Writes one JSON line per measurement to $PROOF_227408_OUT.
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { monitorEventLoopDelay } from "node:perf_hooks";
import { expect, it } from "vitest";
import { observeOwnedDirectory } from "./owned-directory-observation.js";

const out = process.env.PROOF_227408_OUT ?? "";
const arm = process.env.PROOF_227408_ARM ?? "local";
const configured: Array<{ name: string; base: string }> = JSON.parse(
  process.env.PROOF_227408_BASES || "[]",
);
const spellings = configured.length ? configured : [{ name: "tmpdir", base: os.tmpdir() }];
const replacements = spellings
  .flatMap(({ name, base }) => [
    [base, `<TEMP-${name}>`],
    [fs.realpathSync.native(base), "<TEMP-long>"],
  ])
  .toSorted((a, b) => b[0].length - a[0].length);
const redact = (value: unknown) => {
  let text = String(value);
  for (const [from, to] of replacements) {
    text = text.split(from).join(to).split(from.toLowerCase()).join(to);
  }
  return text;
};
const record = (row: Record<string, unknown>) => {
  const line = JSON.stringify({ arm, ...row });
  if (out) {
    fs.appendFileSync(out, line + "\n");
  } else {
    process.stderr.write(line + "\n");
  }
};
const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

function fixture(base: string, label: string) {
  const parent = fs.mkdtempSync(path.join(base, `p227408-${label}-`));
  return { parent, root: path.join(parent, "openclaw-planner-root") };
}

async function admitted(calls: unknown[]) {
  const started = Date.now();
  while (!calls.length && Date.now() - started < 5_000) {
    await sleep(25);
  }
  await sleep(300);
  return calls.length > 0;
}

it(
  "measures native watched-root deletion, recovery and controls",
  async () => {
    record({
      kind: "env",
      platform: process.platform,
      node: process.version,
      os: os.release(),
      spellings: spellings.map((entry) => `${entry.name}:${entry.base.includes("~") ? "has~" : "no~"}`),
    });

    for (const { name, base } of spellings) {
      // A. Raw Node fs.watch on the root, then delete the root: native event shape and rate.
      {
        const { parent, root } = fixture(base, "raw");
        fs.mkdirSync(root);
        const events: Array<[string, string | null]> = [];
        const watcher = fs.watch(root, { persistent: false }, (event, filename) => {
          events.push([event, filename === null ? null : String(filename)]);
        });
        watcher.on("error", (error) => events.push(["error", String(error)]));
        await sleep(200);
        fs.rmSync(root, { recursive: true, force: true });
        await sleep(1_000);
        watcher.close();
        const kinds = [...new Set(events.map(([event, filename]) => `${event}|${redact(filename)}`))];
        record({ kind: "raw", spelling: name, eventsIn1s: events.length, distinct: kinds.slice(0, 4) });
        fs.rmSync(parent, { recursive: true, force: true });
      }

      // B. observeOwnedDirectory on the root, delete it, then recreate it.
      {
        const { parent, root } = fixture(base, "obs");
        fs.mkdirSync(root);
        const calls: Array<[string | undefined, string | undefined]> = [];
        const observer = observeOwnedDirectory(root, (filename, event) => {
          calls.push([filename, event]);
        });
        const ready = await admitted(calls);
        calls.length = 0;
        const delay = monitorEventLoopDelay({ resolution: 10 });
        delay.enable();
        const deletedAt = performance.now();
        fs.rmSync(root, { recursive: true, force: true });
        await sleep(3_000);
        delay.disable();
        const afterDelete = calls.length;
        const shapes = [...new Set(calls.map(([f, e]) => `${e}|${redact(f)}`))].slice(0, 4);
        fs.mkdirSync(root);
        await sleep(500);
        let recoveredMs: number | null = null;
        const recreatedAt = performance.now();
        for (let n = 0; n < 40 && recoveredMs === null; n++) {
          fs.writeFileSync(path.join(root, `probe-${n}.txt`), "x");
          await sleep(250);
          if (calls.some(([filename]) => typeof filename === "string" && /^probe-\d+\.txt$/.test(filename))) {
            recoveredMs = Math.round(performance.now() - recreatedAt);
          }
        }
        record({
          kind: "root-delete",
          spelling: name,
          admitted: ready,
          callbacksIn3sAfterDelete: afterDelete,
          callbackShapes: shapes,
          loopDelayMaxMs: Math.round(delay.max / 1e6),
          loopDelayP99Ms: Math.round(delay.percentile(99) / 1e6),
          recoveredAfterRecreateMs: recoveredMs,
          windowMs: Math.round(recreatedAt - deletedAt),
          isWatching: observer.isWatching(),
        });
        observer.close();
        await sleep(200);
        fs.rmSync(parent, { recursive: true, force: true });
      }

      // C. Sibling control: delete "<root>-sibling" next to an observed root.
      {
        const { parent, root } = fixture(base, "sib");
        const sibling = root + "-sibling";
        fs.mkdirSync(root);
        fs.mkdirSync(sibling);
        const calls: Array<[string | undefined, string | undefined]> = [];
        const observer = observeOwnedDirectory(root, (filename, event) => calls.push([filename, event]));
        const siblingObserver = observeOwnedDirectory(sibling, () => {});
        await admitted(calls);
        calls.length = 0;
        fs.rmSync(sibling, { recursive: true, force: true });
        await sleep(1_500);
        const afterSiblingDelete = calls.length;
        fs.writeFileSync(path.join(root, "after-sibling.txt"), "x");
        await sleep(1_000);
        record({
          kind: "sibling-delete",
          spelling: name,
          rootCallbacksAfterSiblingDelete: afterSiblingDelete,
          rootStillDelivers: calls.some(([filename]) => filename === "after-sibling.txt"),
        });
        siblingObserver.close();
        observer.close();
        await sleep(200);
        fs.rmSync(parent, { recursive: true, force: true });
      }

      // D. Child control: delete a subdirectory inside the observed root.
      {
        const { parent, root } = fixture(base, "child");
        fs.mkdirSync(path.join(root, "sub"), { recursive: true });
        const calls: Array<[string | undefined, string | undefined]> = [];
        const observer = observeOwnedDirectory(root, (filename, event) => calls.push([filename, event]));
        await admitted(calls);
        calls.length = 0;
        fs.rmSync(path.join(root, "sub"), { recursive: true, force: true });
        await sleep(1_500);
        const childCalls = calls.length;
        const shapes = [...new Set(calls.map(([f, e]) => `${e}|${redact(f)}`))].slice(0, 4);
        fs.writeFileSync(path.join(root, "after-child.txt"), "x");
        await sleep(1_000);
        record({
          kind: "child-delete",
          spelling: name,
          callbacksAfterChildDelete: childCalls,
          callbackShapes: shapes,
          rootStillDelivers: calls.some(([filename]) => filename === "after-child.txt"),
        });
        observer.close();
        await sleep(200);
        fs.rmSync(parent, { recursive: true, force: true });
      }
    }
    expect(spellings.length).toBeGreaterThan(0);
  },
  180_000,
);
'@
[System.IO.File]::WriteAllText((Join-Path (Get-Location).Path $TestRel), $ts)

function Invoke-Arm($Arm) {
  $jsonl = Join-Path $env:PROOF_OUT ($Arm + '.jsonl')
  $env:PROOF_227408_OUT = $jsonl
  $env:PROOF_227408_ARM = $Arm
  $log = Join-Path $env:PROOF_OUT ($Arm + '-vitest.log')
  node --import ./scripts/tsx.mjs scripts/test-projects.mts $TestRel *> $log
  $rc = $LASTEXITCODE
  Write-Host ''
  Write-Host ('== arm ' + $Arm + ': vitest exit=' + $rc)
  Get-Content $log | Where-Object { $_ -match '(Test Files|Tests)\s+\d' } | Select-Object -First 2 | ForEach-Object { Write-Host ('  ' + $_.Trim()) }
  if (Test-Path $jsonl) { Get-Content $jsonl | ForEach-Object { Write-Host $_ } } else { Write-Host 'no measurements written' }
  return $rc
}

$rcHead = Invoke-Arm 'head'
git fetch -q --no-tags --depth 1 origin $Base
if ($LASTEXITCODE -ne 0) { Write-Output ('base fetch failed rc=' + $LASTEXITCODE); exit 2 }
git checkout $Base -- $Files
if ($LASTEXITCODE -ne 0) { Write-Output ('base checkout failed rc=' + $LASTEXITCODE); exit 2 }
$left = (git diff --name-only $Base -- $Files | Measure-Object).Count
Write-Output ''
Write-Output ('base arm: changed source files differing from base = ' + $left)
if ($left -ne 0) { exit 2 }
$rcBase = Invoke-Arm 'base'
git checkout $Head -- $Files

Write-Output ''
Write-Output ('vitest exits: head=' + $rcHead + ' base=' + $rcBase)
if ($rcHead -ne 0 -or $rcBase -ne 0) { exit 1 }
exit 0
